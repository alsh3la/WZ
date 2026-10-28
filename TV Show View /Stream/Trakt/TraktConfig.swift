import Foundation

/// Central Trakt configuration. The app signs in with PKCE, so there is no client secret anywhere.
/// Info.plist keys (filled from an untracked .xcconfig):
///   `TraktClientID`      your Trakt Client ID
///   `TraktRedirectHost`  host of your https redirect page, e.g. "grim-trakt.me.workers.dev" (see worker.js)
enum TraktConfig {
    static let baseURL = URL(string: "https://api.trakt.tv")!
    static let authorizeURL = URL(string: "https://auth.trakt.tv/oauth/authorize")!
    static let apiVersion = "2"

    /// Path part of the redirect. Register `redirectURI` exactly as-is in the Trakt app settings.
    static let redirectPath = "/trakt/callback"

    /// The redirect page (worker.js) forwards the browser to `grim://trakt-callback?...`, and
    /// ASWebAuthenticationSession intercepts that scheme. No Associated Domains entitlement needed.
    static let appCallbackScheme = "grim"

    static var clientID: String { value(for: "TraktClientID") }
    static var redirectHost: String { value(for: "TraktRedirectHost") }
    static var redirectURI: String { "https://\(redirectHost)\(redirectPath)" }

    static var isConfigured: Bool { !clientID.isEmpty && !redirectHost.isEmpty }

    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Grim/\(version) (iOS)"
    }

    /// Step 3 of the PKCE flow: the page the in-app browser session opens.
    static func authorizationURL(codeChallenge: String, state: String) -> URL? {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: TraktPKCE.challengeMethod)
        ]
        return components?.url
    }

    private static func value(for key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unresolved build setting such as "$(TRAKT_CLIENT_ID)" means the xcconfig isn't applied.
        return trimmed.hasPrefix("$(") ? "" : trimmed
    }
}

extension URLRequest {
    /// Headers required on every Trakt API request.
    mutating func applyTraktHeaders(token: String?) {
        setValue("application/json", forHTTPHeaderField: "Content-Type")
        setValue(TraktConfig.apiVersion, forHTTPHeaderField: "trakt-api-version")
        setValue(TraktConfig.clientID, forHTTPHeaderField: "trakt-api-key")
        setValue(TraktConfig.userAgent, forHTTPHeaderField: "User-Agent")
        if let token {
            setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }
}
