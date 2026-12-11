//
//  TraktPKCE.swift
//  Grim
//
//  Created by rs on 28/10/2026.
//


import Foundation
import CryptoKit
import Security

/// One PKCE pair per sign-in (RFC 7636). Create it, use it for a single authorize + token exchange,
/// then drop it. Trakt only supports the S256 method.
struct TraktPKCE: Sendable {
    /// 64 characters from the base64url alphabet (A-Z a-z 0-9 - _), inside the 43-128 range the spec allows.
    let verifier: String

    /// base64url(SHA-256(verifier)) without padding.
    var challenge: String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    static let challengeMethod = "S256"

    init() {
        verifier = Self.randomToken(byteCount: 48)
    }

    /// Opaque anti-CSRF value echoed back by Trakt in the redirect.
    static func randomState() -> String {
        randomToken(byteCount: 24)
    }

    private static func randomToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "Secure random generation failed")
        return Data(bytes).base64URLEncodedString()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}