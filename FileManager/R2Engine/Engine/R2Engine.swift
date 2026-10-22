//
//  R2Engine.swift
//  R2Engine
//
//  S3-compatible engine for Cloudflare R2: list / upload / download / delete /
//  presign, signed with AWS Signature V4.
//
//  URLs are PATH-style (https://<account>.r2.cloudflarestorage.com/<bucket>/<key>).
//  Virtual-host style (<bucket>.<account>.…) breaks for bucket names with dots
//  (TLS wildcard certs only cover one label) and for ListBuckets.
//

import Foundation

public final class R2Engine: @unchecked Sendable {

    public let credentials: R2Credentials
    public let session: URLSession
    public let signer: AWSV4Signer

    public init(credentials: R2Credentials, session: URLSession = .shared) {
        self.credentials = credentials
        self.session = session
        self.signer = AWSV4Signer(credentials: credentials)
    }

    // MARK: - URL building

    /// Builds `https://<endpoint>/<bucket>/<key>?<query>` with strict percent-encoding.
    /// Pass `nil` for a query value to emit a bare flag (`?delete`).
    public func makeURL(bucket: String? = nil,
                        key: String? = nil,
                        query: [(String, String?)] = []) throws -> URL {
        guard !credentials.accountId.r2Trimmed.isEmpty else { throw R2Error.missingAccountId }
        var path = "/"
        if let bucket {
            let b = bucket.r2Trimmed
            guard !b.isEmpty else { throw R2Error.bucketMissing }
            path += b.r2PercentEncoded()
            if let key {
                guard !key.isEmpty else { throw R2Error.invalidInput("Object key is empty.") }
                path += "/" + key.r2PercentEncoded(keepingSlash: true)
            }
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = credentials.endpointHost
        comps.percentEncodedPath = path
        if !query.isEmpty {
            comps.percentEncodedQuery = query.map { name, value in
                if let value { return name.r2PercentEncoded() + "=" + value.r2PercentEncoded() }
                return name.r2PercentEncoded()
            }.joined(separator: "&")
        }
        guard let url = comps.url else { throw R2Error.invalidURL("endpoint \(credentials.endpointHost)") }
        return url
    }

    // MARK: - List buckets (S3 — works without a Cloudflare API token)

    public func listBuckets() async throws -> [R2Bucket] {
        var request = URLRequest(url: try makeURL())
        request.httpMethod = "GET"
        let (data, _) = try await sendSigned(&request)
        let xml = R2XMLParser(recordTags: ["Bucket"])
        try xml.parse(data)
        return xml.records("Bucket").compactMap { r in
            guard let name = r.fields["Name"]?.r2Trimmed, !name.isEmpty else { return nil }
            let date = r.fields["CreationDate"].flatMap {
                R2DateFormatter.parseISO8601($0.r2Trimmed) ?? R2DateFormatter.parseS3Date($0.r2Trimmed)
            }
            return R2Bucket(name: name, creationDate: date, location: nil)
        }
    }

    // MARK: - List objects (v2)

    public func listObjects(bucket: String,
                            prefix: String? = nil,
                            delimiter: String? = "/",
                            maxKeys: Int = 500,
                            continuationToken: String? = nil) async throws -> R2ListResult {
        var query: [(String, String?)] = [("list-type", "2"),
                                          ("max-keys", String(min(max(maxKeys, 1), 1000)))]
        if let prefix, !prefix.isEmpty { query.append(("prefix", prefix)) }
        if let delimiter, !delimiter.isEmpty { query.append(("delimiter", delimiter)) }
        if let continuationToken, !continuationToken.isEmpty {
            query.append(("continuation-token", continuationToken))
        }
        var request = URLRequest(url: try makeURL(bucket: bucket, query: query))
        request.httpMethod = "GET"
        let (data, _) = try await sendSigned(&request)

        let xml = R2XMLParser(recordTags: ["Contents", "CommonPrefixes"])
        try xml.parse(data)

        let objects: [R2Object] = xml.records("Contents").compactMap { r in
            guard let key = r.fields["Key"], !key.isEmpty else { return nil }
            let modified = r.fields["LastModified"].flatMap { R2DateFormatter.parseS3Date($0.r2Trimmed)
                ?? R2DateFormatter.parseISO8601($0.r2Trimmed) } ?? Date()
            return R2Object(key: key,
                            size: Int64(r.fields["Size"]?.r2Trimmed ?? "0") ?? 0,
                            lastModified: modified,
                            etag: r.fields["ETag"]?.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n")),
                            storageClass: r.fields["StorageClass"]?.r2Trimmed)
        }
        let prefixes = xml.records("CommonPrefixes").compactMap { $0.fields["Prefix"] }
        return R2ListResult(objects: objects,
                            commonPrefixes: prefixes,
                            isTruncated: xml.topLevel["IsTruncated"]?.r2Trimmed.lowercased() == "true",
                            continuationToken: xml.topLevel["ContinuationToken"],
                            nextContinuationToken: xml.topLevel["NextContinuationToken"])
    }

    // MARK: - Upload

    /// Streams a file from disk (UNSIGNED-PAYLOAD over HTTPS) — no memory spike for big files.
    public func putObject(bucket: String,
                          key: String,
                          fileURL: URL,
                          contentType: String = "application/octet-stream",
                          metadata: [String: String]? = nil,
                          progress: R2ProgressHandler? = nil) async throws {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (k, v) in metadata ?? [:] {
            request.setValue(v, forHTTPHeaderField: "x-amz-meta-\(k.lowercased())")
        }
        try signer.sign(request: &request, unsignedPayload: true)
        let (data, http) = try await R2Transfer.upload(request: request, fromFile: fileURL,
                                                       configuration: session.configuration,
                                                       progress: progress)
        try validate(http, data)
    }

    /// Uploads in-memory data (written to a temp file, then streamed).
    public func putObject(bucket: String,
                          key: String,
                          data: Data,
                          contentType: String = "application/octet-stream",
                          metadata: [String: String]? = nil,
                          progress: R2ProgressHandler? = nil) async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("r2up-\(UUID().uuidString)")
        do { try data.write(to: tmp, options: .atomic) }
        catch { throw R2Error.ioError("Couldn't stage upload: \(error.localizedDescription)") }
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await putObject(bucket: bucket, key: key, fileURL: tmp, contentType: contentType,
                            metadata: metadata, progress: progress)
    }

    // MARK: - Download

    public func downloadObject(bucket: String,
                               key: String,
                               to destination: URL,
                               progress: R2ProgressHandler? = nil) async throws -> URL {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "GET"
        try signer.sign(request: &request, payload: Data())
        let (data, http) = try await R2Transfer.download(request: request, to: destination,
                                                         configuration: session.configuration,
                                                         progress: progress)
        try validate(http, data)
        return destination
    }

    public func getObject(bucket: String,
                          key: String,
                          progress: R2ProgressHandler? = nil) async throws -> (Data, HTTPURLResponse) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("r2dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "GET"
        try signer.sign(request: &request, payload: Data())
        let (errBody, http) = try await R2Transfer.download(request: request, to: tmp,
                                                            configuration: session.configuration,
                                                            progress: progress)
        try validate(http, errBody)
        do { return (try Data(contentsOf: tmp), http) }
        catch { throw R2Error.ioError(error.localizedDescription) }
    }

    // MARK: - Delete

    public func deleteObject(bucket: String, key: String) async throws {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "DELETE"
        _ = try await sendSigned(&request)
    }

    /// Batch delete (≤1000 keys per request). Per-key failures are reported, not swallowed.
    public func deleteObjects(bucket: String, keys: [String]) async throws {
        var start = 0
        while start < keys.count {
            let chunk = Array(keys[start..<min(start + 1000, keys.count)])
            try Task.checkCancellation()
            try await deleteBatch(bucket: bucket, keys: chunk)
            start += 1000
        }
    }

    private func deleteBatch(bucket: String, keys: [String]) async throws {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Delete><Quiet>true</Quiet>"
        for k in keys { xml += "<Object><Key>\(Self.xmlEscape(k))</Key></Object>" }
        xml += "</Delete>"
        let body = Data(xml.utf8)

        var request = URLRequest(url: try makeURL(bucket: bucket, query: [("delete", nil)]))
        request.httpMethod = "POST"
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.setValue(AWSV4Signer.md5Base64(body), forHTTPHeaderField: "Content-MD5")   // required by S3
        let (data, _) = try await sendSigned(&request, payload: body)

        // 200 OK can still carry per-key <Error> entries.
        let parser = R2XMLParser(recordTags: ["Error"])
        try? parser.parse(data)
        if let first = parser.records("Error").first {
            let n = parser.records("Error").count
            throw R2Error.ioError("\(n) object\(n == 1 ? "" : "s") couldn't be deleted (\(first.fields["Code"] ?? "error") on \(first.fields["Key"] ?? "?")).")
        }
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }

    // MARK: - Presigned URL

    /// Presigned URL for temporary access (1…604800 s).
    public func presignedURL(bucket: String,
                             key: String,
                             method: String = "GET",
                             ttl: TimeInterval = 3600,
                             extraQuery: [URLQueryItem] = []) throws -> URL {
        let query = extraQuery.map { ($0.name, Optional($0.value ?? "")) }
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key, query: query))
        request.httpMethod = method
        try signer.sign(request: &request, presignTTL: ttl)
        guard let url = request.url else { throw R2Error.invalidURL("presigned URL") }
        return url
    }

    // MARK: - Head

    public struct ObjectMetadata: Sendable {
        public let contentLength: Int64
        public let contentType: String
        public let etag: String?
        public let lastModified: Date?
        public let userMetadata: [String: String]
    }

    public func headObject(bucket: String, key: String) async throws -> ObjectMetadata {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "HEAD"
        let (_, http) = try await sendSigned(&request)

        let etag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        var meta: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            guard let name = (k as? String)?.lowercased(), name.hasPrefix("x-amz-meta-"),
                  let value = v as? String else { continue }
            meta[String(name.dropFirst("x-amz-meta-".count))] = value
        }
        return ObjectMetadata(
            contentLength: Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0,
            contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream",
            etag: etag,
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
                .flatMap { R2HTTPDateFormatter.httpFormatter.date(from: $0) },
            userMetadata: meta)
    }

    // MARK: - Plumbing

    private func sendSigned(_ request: inout URLRequest,
                            payload: Data = Data()) async throws -> (Data, HTTPURLResponse) {
        try signer.sign(request: &request, payload: payload)
        if !payload.isEmpty { request.httpBody = payload }
        let result: (Data, URLResponse)
        do { result = try await session.data(for: request) }
        catch { throw R2Error.from(error) }
        guard let http = result.1 as? HTTPURLResponse else { throw R2Error.invalidResponse }
        try validate(http, result.0)
        return (result.0, http)
    }

    private func validate(_ http: HTTPURLResponse, _ data: Data) throws {
        guard (200...299).contains(http.statusCode) else {
            throw R2Error.fromHTTP(status: http.statusCode, body: data,
                                   requestId: http.value(forHTTPHeaderField: "cf-ray"))
        }
    }
}

// MARK: - HTTP Date formatter

enum R2HTTPDateFormatter {
    static let httpFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
}