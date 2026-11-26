//
//  URLValidator.swift
//  Security — decides whether Grim may fetch a URL on the user's behalf (SSRF guard).
//
//  Rules: https only (http optional), no credentials in the URL, standard ports only, no
//  localhost / .local / single-label hosts, no IP literals in private, loopback, link-local,
//  CGNAT, multicast or reserved ranges, and — before connecting — every DNS answer must be public.
//  Redirects are re-validated hop by hop (see WebsiteFetchService.RedirectGuard).
//
//  Known limit: URLSession resolves DNS again when it connects, so a hostile DNS server could
//  answer differently the second time (DNS rebinding). On iOS the only fetches are user-initiated,
//  there is no intranet service behind the app to reach, and the response is size- and type-capped.
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

struct URLValidator: Sendable {

    struct Policy: Sendable {
        var allowHTTP = false
        var maxURLLength = 2048
        var allowedPorts: Set<Int> = [443]
    }

    enum Rejection: Error, Equatable, LocalizedError {
        case malformed
        case tooLong
        case scheme(String)
        case credentials
        case port(Int)
        case localHostname(String)
        case privateAddress(String)
        case unresolvable(String)

        var errorDescription: String? {
            switch self {
            case .malformed:              return "That link isn’t a valid web address."
            case .tooLong:                return "That link is too long."
            case .scheme(let s):          return "Only https links can be read (got “\(s)”)."
            case .credentials:            return "Links containing a username or password aren’t fetched."
            case .port(let p):            return "Port \(p) isn’t allowed."
            case .localHostname(let h):   return "“\(h)” is a local network name and isn’t fetched."
            case .privateAddress(let h):  return "“\(h)” points to a private network address and isn’t fetched."
            case .unresolvable(let h):    return "Couldn’t look up “\(h)”."
            }
        }
    }

    var policy = Policy()

    init(policy: Policy = Policy()) {
        self.policy = policy
        if policy.allowHTTP { self.policy.allowedPorts.insert(80) }
    }

    // MARK: Static checks (no network)

    func validate(_ url: URL) -> Result<URL, Rejection> {
        guard url.absoluteString.count <= policy.maxURLLength else { return .failure(.tooLong) }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased() else { return .failure(.malformed) }
        guard scheme == "https" || (policy.allowHTTP && scheme == "http") else { return .failure(.scheme(scheme)) }
        guard comps.user == nil, comps.password == nil else { return .failure(.credentials) }

        let defaultPort = scheme == "https" ? 443 : 80
        let port = comps.port ?? defaultPort
        guard policy.allowedPorts.contains(port) else { return .failure(.port(port)) }

        guard var host = comps.host?.lowercased(), !host.isEmpty else { return .failure(.malformed) }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return .failure(.malformed) }

        if let bytes = Self.ipv4Bytes(host) {
            return Self.isPublicIPv4(bytes) ? .success(url) : .failure(.privateAddress(host))
        }
        if let bytes = Self.ipv6Bytes(host) {
            return Self.isPublicIPv6(bytes) ? .success(url) : .failure(.privateAddress(host))
        }

        // Hostname rules.
        let localSuffixes = [".local", ".localhost", ".internal", ".lan", ".home", ".intranet", ".corp", ".home.arpa"]
        if host == "localhost" || localSuffixes.contains(where: { host.hasSuffix($0) }) {
            return .failure(.localHostname(host))
        }
        let labels = host.split(separator: ".")
        guard labels.count >= 2 else { return .failure(.localHostname(host)) }
        // Numeric/hex tricks such as "2130706433" or "0x7f.1" that resolvers may treat as IPs.
        if let last = labels.last, last.allSatisfy({ $0.isNumber }) { return .failure(.privateAddress(host)) }
        if labels.contains(where: { $0.lowercased().hasPrefix("0x") && $0.dropFirst(2).allSatisfy(\.isHexDigit) }) {
            return .failure(.privateAddress(host))
        }
        guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { return .failure(.malformed) }
        return .success(url)
    }

    func isAllowed(_ url: URL) -> Bool {
        if case .success = validate(url) { return true }
        return false
    }

    // MARK: DNS check

    /// Static checks plus: every address the host resolves to must be public.
    func validateResolving(_ url: URL) async -> Result<URL, Rejection> {
        let first = validate(url)
        guard case .success = first, let host = url.host?.lowercased() else { return first }
        if Self.ipv4Bytes(host) != nil || Self.ipv6Bytes(host) != nil { return first }
        let addresses = await Self.resolve(host)
        guard !addresses.isEmpty else { return .failure(.unresolvable(host)) }
        for address in addresses {
            switch address {
            case .v4(let b) where !Self.isPublicIPv4(b): return .failure(.privateAddress(host))
            case .v6(let b) where !Self.isPublicIPv6(b): return .failure(.privateAddress(host))
            default: continue
            }
        }
        return first
    }

    enum Address: Equatable { case v4([UInt8]), v6([UInt8]) }

    static func resolve(_ host: String) async -> [Address] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = Int32(SOCK_STREAM)
                var result: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(first) }
                var out: [Address] = []
                var cursor: UnsafeMutablePointer<addrinfo>? = first
                while let info = cursor {
                    if info.pointee.ai_family == AF_INET, let sa = info.pointee.ai_addr {
                        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                            var addr = sin.pointee.sin_addr
                            out.append(.v4(withUnsafeBytes(of: &addr) { Array($0) }))
                        }
                    } else if info.pointee.ai_family == AF_INET6, let sa = info.pointee.ai_addr {
                        sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                            var addr = sin6.pointee.sin6_addr
                            out.append(.v6(withUnsafeBytes(of: &addr) { Array($0) }))
                        }
                    }
                    cursor = info.pointee.ai_next
                }
                continuation.resume(returning: out)
            }
        }
    }

    // MARK: Address classification

    static func ipv4Bytes(_ s: String) -> [UInt8]? {
        var addr = in_addr()
        guard inet_pton(AF_INET, s, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func ipv6Bytes(_ s: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, s, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func isPublicIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _):            return false   // this-network, private, loopback
        case (100, 64...127):                      return false   // CGNAT
        case (169, 254):                           return false   // link-local / cloud metadata
        case (172, 16...31):                       return false
        case (192, 168):                           return false
        case (192, 0) where b[2] == 0 || b[2] == 2: return false  // IETF assignments, TEST-NET-1
        case (198, 18...19):                       return false   // benchmarking
        case (198, 51) where b[2] == 100:          return false   // TEST-NET-2
        case (203, 0) where b[2] == 113:           return false   // TEST-NET-3
        case (224...255, _):                       return false   // multicast, reserved, broadcast
        default:                                   return true
        }
    }

    static func isPublicIPv6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b.allSatisfy({ $0 == 0 }) { return false }                                   // ::
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return false }              // ::1
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {         // ::ffff:a.b.c.d
            return isPublicIPv4(Array(b[12..<16]))
        }
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b {                // 64:ff9b::/96 NAT64
            return isPublicIPv4(Array(b[12..<16]))
        }
        if b[0] & 0xfe == 0xfc { return false }                                          // fc00::/7 unique local
        if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return false }                          // fe80::/10 link-local
        if b[0] == 0xfe && b[1] & 0xc0 == 0xc0 { return false }                          // fec0::/10 site-local (deprecated)
        if b[0] == 0xff { return false }                                                 // multicast
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return false } // 2001:db8::/32 documentation
        return true
    }
}
