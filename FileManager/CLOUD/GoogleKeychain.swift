//
//  GoogleAuth.swift
//  Google sign-in (OAuth 2.0 + PKCE, no SDK) for the Library Cloud view.
//
//  SETUP
//  1. Google Cloud Console → APIs & Services → enable "Google Drive API".
//  2. Credentials → Create OAuth client ID → type "iOS", bundle ID = your app's.
//  3. Paste the client ID into `GoogleAuth.clientID` below.
//  4. Info.plist → URL Types → add URL scheme:
//     com.googleusercontent.apps.<your-client-id-prefix>   (reversed client ID)
//

import SwiftUI
import AuthenticationServices
import CryptoKit
import Security

// MARK: - Keychain

private enum GoogleKeychain {
    private static let service = "GoogleAuth"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - Auth

enum GoogleAuthError: LocalizedError {
    case notConfigured, cancelled, badResponse, server(String), signedOut

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Set GoogleAuth.clientID in GoogleAuth.swift."
        case .cancelled:     return "Sign-in cancelled."
        case .badResponse:   return "Unexpected response from Google."
        case .server(let m): return m
        case .signedOut:     return "Signed out. Sign in again."
        }
    }
}

@MainActor
final class GoogleAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {

    static let shared = GoogleAuth()

    /// <-- PASTE iOS OAuth client ID here.
    static let clientID = "686259148484-lpnphol2mulu1at5t06uf6rn8thrro5f.apps.googleusercontent.com"
    static let scopes = "openid email https://www.googleapis.com/auth/drive"

    private static var redirectScheme: String {
        "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
    }
    private static var redirectURI: String { redirectScheme + ":/oauth2redirect" }
    private static var isConfigured: Bool { !clientID.hasPrefix("YOUR_") }

    @Published private(set) var isSignedIn: Bool
    @Published private(set) var email: String?

    private var accessToken: String?
    private var expiry = Date.distantPast
    private var session: ASWebAuthenticationSession?

    private override init() {
        isSignedIn = GoogleKeychain.get("refresh.v2") != nil
        email = UserDefaults.standard.string(forKey: "google.email")
        super.init()
    }

    // MARK: Sign in / out

    func signIn() async throws {
        guard Self.isConfigured else { throw GoogleAuthError.notConfigured }

        let verifier = Self.randomString(64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomString(16)

        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: Self.clientID),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scopes),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent")
        ]

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: Self.redirectScheme) { url, err in
                if let url { cont.resume(returning: url) }
                else { cont.resume(throwing: err ?? GoogleAuthError.cancelled) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            self.session = s
            if !s.start() { cont.resume(throwing: GoogleAuthError.cancelled) }
        }
        session = nil

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value { throw GoogleAuthError.server(err) }
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else { throw GoogleAuthError.badResponse }

        let t = try await tokenRequest([
            "client_id": Self.clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": Self.redirectURI
        ])
        guard let refresh = t.refresh_token else { throw GoogleAuthError.badResponse }
        GoogleKeychain.set(refresh, for: "refresh.v2")
        accessToken = t.access_token
        expiry = Date().addingTimeInterval(TimeInterval(t.expires_in))
        if let idt = t.id_token, let mail = Self.email(fromJWT: idt) {
            email = mail
            UserDefaults.standard.set(mail, forKey: "google.email")
        }
        isSignedIn = true
    }

    func signOut() {
        GoogleKeychain.delete("refresh.v2")
        UserDefaults.standard.removeObject(forKey: "google.email")
        accessToken = nil
        expiry = .distantPast
        email = nil
        isSignedIn = false
    }

    /// Valid access token, refreshing when needed.
    func validToken() async throws -> String {
        if let t = accessToken, expiry > Date().addingTimeInterval(60) { return t }
        guard let refresh = GoogleKeychain.get("refresh.v2") else { throw GoogleAuthError.signedOut }
        do {
            let t = try await tokenRequest([
                "client_id": Self.clientID,
                "refresh_token": refresh,
                "grant_type": "refresh_token"
            ])
            accessToken = t.access_token
            expiry = Date().addingTimeInterval(TimeInterval(t.expires_in))
            return t.access_token
        } catch GoogleAuthError.server(let m) where m.contains("invalid_grant") {
            signOut()
            throw GoogleAuthError.signedOut
        }
    }

    // MARK: Token endpoint

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let id_token: String?
    }

    private func tokenRequest(_ params: [String: String]) async throws -> TokenResponse {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = Data((c.percentEncodedQuery ?? "").utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GoogleAuthError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw GoogleAuthError.server(msg ?? "HTTP \(http.statusCode)")
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    // MARK: Presentation

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }

    // MARK: Helpers

    private static func randomString(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return String(base64URL(Data(b)).prefix(n))
    }

    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func email(fromJWT jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var s = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return obj["email"] as? String
    }
}
