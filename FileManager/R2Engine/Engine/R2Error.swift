//
//  R2Error.swift
//  R2Engine
//
//  Typed errors for the R2 engine.
//

import Foundation

public enum R2Error: Error, LocalizedError, Equatable, Sendable, Identifiable {
    case missingCredentials
    case missingAccountId
    case missingApiToken
    case keychainFailure(OSStatus)
    case invalidURL(String)
    case invalidInput(String)
    case invalidResponse
    case httpError(status: Int, body: String, requestId: String?)
    case api(String)                 // Cloudflare Native API said success=false
    case decoding(String)
    case signing(String)
    case oauth(String)
    case ioError(String)
    case cancelled
    case notImplemented(String)
    case bucketMissing
    case objectMissing
    case requestTimeout

    public var id: String { String(describing: self) }

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:   return "R2 credentials are not configured."
        case .missingAccountId:     return "Cloudflare Account ID is required."
        case .missingApiToken:      return "A Cloudflare API token is required for this action."
        case .keychainFailure(let s): return "Keychain failure (status \(s))."
        case .invalidURL(let msg):  return "Invalid URL: \(msg)"
        case .invalidInput(let msg): return msg
        case .invalidResponse:      return "Invalid response from server."
        case .httpError(let s, let body, _):
            let hint = (s == 401 || s == 403) ? " Check your credentials and token permissions." : ""
            return "HTTP \(s): \(body.prefix(256))\(hint)"
        case .api(let msg):         return "Cloudflare: \(msg)"
        case .decoding(let msg):    return "Decoding error: \(msg)"
        case .signing(let msg):     return "Signing error: \(msg)"
        case .oauth(let msg):       return "Sign-in error: \(msg)"
        case .ioError(let msg):     return msg
        case .cancelled:            return "Operation cancelled."
        case .notImplemented(let msg): return "Not implemented: \(msg)"
        case .bucketMissing:        return "Bucket not found."
        case .objectMissing:        return "Object not found."
        case .requestTimeout:       return "Request timed out."
        }
    }

    /// Cloudflare request id (cf-ray) — useful when filing tickets.
    public var requestId: String? {
        if case .httpError(_, _, let rid) = self { return rid }
        return nil
    }

    public var requiresReauth: Bool {
        if case .httpError(let s, _, _) = self { return s == 401 }
        if case .oauth = self { return true }
        return false
    }
}

// MARK: - Mapping helpers

extension R2Error {

    /// Maps any thrown error (URLError, CancellationError, …) to an `R2Error`.
    static func from(_ error: Error) -> R2Error {
        if let e = error as? R2Error { return e }
        if error is CancellationError { return .cancelled }
        if let e = error as? URLError {
            switch e.code {
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .requestTimeout
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .ioError("No internet connection.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .ioError("Can't reach Cloudflare R2 — check the account ID and your connection.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return .ioError("Secure connection failed: \(e.localizedDescription)")
            default:
                return .ioError(e.localizedDescription)
            }
        }
        return .ioError(error.localizedDescription)
    }

    /// Builds the best error for a non-2xx response. Understands S3 XML errors
    /// (`<Code>` / `<Message>`) and passes Cloudflare JSON through as text.
    static func fromHTTP(status: Int, body: Data, requestId: String?) -> R2Error {
        let text = String(data: body.prefix(16_384), encoding: .utf8) ?? ""
        let code = xmlValue("Code", in: text)
        let message = xmlValue("Message", in: text)
        switch code {
        case "NoSuchBucket": return .bucketMissing
        case "NoSuchKey":    return .objectMissing
        default: break
        }
        if status == 404 && text.isEmpty { return .objectMissing }
        let summary: String
        if let code { summary = message.map { "\(code): \($0)" } ?? code } else { summary = text }
        return .httpError(status: status, body: summary, requestId: requestId)
    }

    private static func xmlValue(_ tag: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
              let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }
}