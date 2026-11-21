//
//  MediaSize.swift
//  Grim
//
//  Created by rs on 21/11/2026.
//


//
//  MediaSize.swift
//  Grim
//
//  File size of a stream, for the Sources / Plugins list (PlayerOptionsPanel).
//  1. Free: parsed from the text the add-on / plugin gives ("💾 1.4 GB", "Size: 812 MB").
//  2. Downloaded files: the size on disk.
//  3. Direct links without one: a tiny ranged request reads the total from the response headers
//     (Content-Range, else Content-Length). The body is never downloaded. HLS has no single size: skipped.
//

import Foundation

enum MediaSize {
    private static let regex = try? NSRegularExpression(
        pattern: #"(?i)(\d{1,4}(?:[.,]\d{1,3})?)\s?(TB|TiB|GB|GiB|MB|MiB)\b"#)

    /// The first size written in `text`, in bytes. Ignores anything under 1 MB (not a video file).
    static func parse(_ text: String?) -> Int64? {
        guard let text, !text.isEmpty, let re = regex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range),
              let numR = Range(m.range(at: 1), in: text), let unitR = Range(m.range(at: 2), in: text),
              let value = Double(text[numR].replacingOccurrences(of: ",", with: ".")) else { return nil }
        let unit = text[unitR].uppercased()
        let factor: Double
        switch unit {
        case "TB": factor = 1e12
        case "TIB": factor = 1_099_511_627_776
        case "GB": factor = 1e9
        case "GIB": factor = 1_073_741_824
        case "MB": factor = 1e6
        default: factor = 1_048_576   // MIB
        }
        let bytes = Int64(value * factor)
        return bytes >= 1_000_000 ? bytes : nil
    }

    /// Size known without the network: the stream's own text, or the file on disk.
    static func known(_ s: StreamSource) -> Int64? {
        if s.url.isFileURL {
            return (try? s.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        }
        return parse(s.detail) ?? parse(s.server)
    }

    /// Worth asking the server: a plain http(s) file (not HLS / relayed playlists).
    static func canProbe(_ s: StreamSource) -> Bool {
        guard s.kind == .direct, !s.url.isFileURL,
              let scheme = s.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return !s.url.absoluteString.lowercased().contains(".m3u8")
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Asks servers for file sizes. One answer per link per session (nil answers too, so a link is asked once).
actor MediaSizeProbe {
    static let shared = MediaSizeProbe()

    private var cache: [String: Int64?] = [:]
    private var inFlight: [String: Task<Int64?, Never>] = [:]

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func cached(_ s: StreamSource) -> Int64?? { cache[s.id] }

    func size(of s: StreamSource) async -> Int64? {
        if let hit = cache[s.id] { return hit }
        if let running = inFlight[s.id] { return await running.value }
        let session = self.session
        let task = Task<Int64?, Never> { await Self.fetch(s, session: session) }
        inFlight[s.id] = task
        let value = await task.value
        inFlight[s.id] = nil
        cache[s.id] = value
        return value
    }

    /// Range bytes=0-0: a 206 carries "Content-Range: bytes 0-0/<total>". A server without range support answers
    /// 200 with the full Content-Length. Only the headers are read; the request is dropped before any body arrives.
    private static func fetch(_ s: StreamSource, session: URLSession) async -> Int64? {
        var req = URLRequest(url: s.url, timeoutInterval: 8)
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (k, v) in s.headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (bytes, resp) = try? await session.bytes(for: req),
              let http = resp as? HTTPURLResponse else { return nil }
        bytes.task.cancel()
        guard (200..<300).contains(http.statusCode) else { return nil }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/"), let total = Int64(range[range.index(after: slash)...]), total > 0 {
            return total
        }
        if http.statusCode == 200, http.expectedContentLength > 1_000_000 { return http.expectedContentLength }
        return nil
    }
}