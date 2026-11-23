//
//  APIProvider.swift
//  Grim · API Keys
//
//  Provider ids, descriptors and the registry (ROADMAP.md §B).
//  Add a provider: one entry in `APIProviderRegistry.all`, then gate its views (INTEGRATION.md).
//

import Foundation

// MARK: - Id

/// Stable provider id. Unknown ids (from a newer keys.json) still decode and are kept.
nonisolated struct APIProviderID: RawRepresentable, Hashable, Codable, Sendable, Identifiable, CustomStringConvertible {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }
    var id: String { rawValue }
    var description: String { rawValue }

    static let imgbb = APIProviderID("imgbb")
    static let openWebNinja = APIProviderID("openWebNinja")
    static let serpApi = APIProviderID("serpApi")
    static let cloudflare = APIProviderID("cloudflare")
    static let omdb = APIProviderID("omdb")
    static let tmdb = APIProviderID("tmdb")
    static let gemini = APIProviderID("gemini")
    static let freeAI = APIProviderID("freeAI")
    static let github = APIProviderID("github")
    static let edgePush = APIProviderID("edgePush")
    static let cloudflareWorkers = APIProviderID("cloudflareWorkers")
}

// MARK: - Descriptor

nonisolated struct APIConsumer: Sendable, Hashable {
    enum Kind: String, Sendable { case swiftUI = "SwiftUI", uikit = "UIKit", service = "Service" }
    let name: String
    let file: String
    let kind: Kind
}

/// How "Test key" works for a provider.
nonisolated enum APIKeyValidation: Sendable, Equatable {
    /// No check exists. The string says why.
    case unavailable(String)
    /// A call that costs nothing.
    case free
    /// A real call that uses quota. The UI asks first; the string says what it costs.
    case costly(String)
}

/// An old Keychain item (another file's own service/account), read only while migrating.
nonisolated struct LegacyKeychainItem: Sendable, Hashable {
    let service: String
    let account: String
}

/// Where an `.external` provider's sign-in lives. Used for the status row and the redactor.
nonisolated struct APIExternalSource: Sendable {
    /// true when the other sign-in has a credential.
    let isSignedIn: @Sendable () -> Bool
    /// Every secret that sign-in holds (only fed to the redactor, never shown).
    let secrets: @Sendable () -> [String]
}

nonisolated struct APIProvider: Sendable, Identifiable {
    enum Management: Sendable, Equatable {
        /// Value comes from a local override, keys.json, or (during migration) the old storage.
        case keyed
        /// Owned by another sign-in. API Manager shows status and Test only.
        case external(String)
    }

    let id: APIProviderID
    let displayName: String
    let symbol: String
    /// Other names accepted in keys.json (case-insensitive).
    let aliases: [String]
    let isSecret: Bool
    let management: Management
    let docsURL: URL?
    let howToGet: String
    let validation: APIKeyValidation
    let consumers: [APIConsumer]
    /// Old plaintext UserDefaults key, read only while migrating (nil = none).
    let legacyDefaultsKey: String?
    /// Old Keychain item, read only while migrating (nil = none).
    var legacyKeychain: LegacyKeychainItem? = nil
    /// Sign-in an `.external` provider reports on.
    var external: APIExternalSource? = nil

    var isKeyed: Bool { management == .keyed }
}

// MARK: - Registry

nonisolated enum APIProviderRegistry {

    private static let reverseSearch = [
        APIConsumer(name: "Reverse Image Search", file: "ReverseImageSearchViewController.swift", kind: .uikit),
        APIConsumer(name: "ReverseImageSearchService", file: "ReverseImageSearchCore.swift", kind: .service),
        APIConsumer(name: "Search Settings", file: "SearchSettingsViewController.swift", kind: .uikit),
    ]

    static let all: [APIProvider] = [
        APIProvider(
            id: .imgbb, displayName: "ImgBB", symbol: "photo.on.rectangle",
            aliases: ["imgbb", "imgBB", "imgbbApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://api.imgbb.com/"),
            howToGet: "Free account at api.imgbb.com → About → API. Hosts the image for OpenWeb Ninja and SerpApi searches.",
            validation: .costly("Uploads a 1×1 image that expires after 60 seconds. Uses one upload."),
            consumers: [reverseSearch[1]],
            legacyDefaultsKey: "ReverseImageSearch.imgbbAPIKey"),
        APIProvider(
            id: .openWebNinja, displayName: "OpenWeb Ninja", symbol: "network",
            aliases: ["openwebninja", "open-web-ninja", "openWebNinjaApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://www.openwebninja.com/"),
            howToGet: "openwebninja.com → Reverse Image Search API → Try for Free.",
            validation: .unavailable("OpenWeb Ninja has no free key check. Run a search to test it."),
            consumers: reverseSearch,
            legacyDefaultsKey: "ReverseImageSearch.openWebNinjaAPIKey"),
        APIProvider(
            id: .serpApi, displayName: "SerpApi", symbol: "magnifyingglass",
            aliases: ["serpapi", "serp-api", "serpApiApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://serpapi.com/manage-api-key"),
            howToGet: "Free tier at serpapi.com (100 searches a month). Used with the google_lens engine.",
            validation: .free,
            consumers: reverseSearch,
            legacyDefaultsKey: "ReverseImageSearch.serpApiAPIKey"),
        APIProvider(
            id: .cloudflare, displayName: "Cloudflare R2", symbol: "cloud.fill",
            aliases: ["cloudflare", "r2"], isSecret: true,
            management: .external("Managed by your R2 sign-in (Library → long-press → Cloudflare R2)."),
            docsURL: URL(string: "https://dash.cloudflare.com/profile/api-tokens"),
            howToGet: "Sign in from the R2 browser. The same sign-in fetches keys.json.",
            validation: .free,
            consumers: [
                APIConsumer(name: "R2 Browser", file: "R2BrowserView.swift", kind: .swiftUI),
                APIConsumer(name: "API key sync", file: "APIKeySync.swift", kind: .service),
            ],
            legacyDefaultsKey: nil,
            external: APIExternalSource(
                isSignedIn: { (try? R2AuthManager.shared.requireCredentials()) != nil },
                secrets: {
                    guard let c = try? R2AuthManager.shared.requireCredentials() else { return [] }
                    return [c.secretAccessKey] + (c.apiToken.map { [$0] } ?? [])
                })),
        APIProvider(
            id: .omdb, displayName: "OMDB", symbol: "film",
            aliases: ["omdb", "omdbapi", "omdbApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://www.omdbapi.com/apikey.aspx"),
            howToGet: "Free key at omdbapi.com/apikey.aspx (activate it from the email). Posters, ratings, plots, IMDb sources and Season Layout › Auto.",
            validation: .costly("Looks up one title. Uses one request from your daily OMDB limit."),
            consumers: [
                APIConsumer(name: "OMDBStore", file: "OMDBInfo.swift", kind: .service),
            ],
            legacyDefaultsKey: "omdb.apiKey"),
        APIProvider(
            id: .tmdb, displayName: "TMDB", symbol: "photo.stack",
            aliases: ["tmdb", "themoviedb", "tmdbApiKey", "tmdbReadToken"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://www.themoviedb.org/settings/api"),
            howToGet: "themoviedb.org → Settings → API. Use the API Read Access Token (v4): it goes in a header. The v3 API Key also works but is sent in the URL.",
            validation: .free,
            consumers: [
                APIConsumer(name: "TMDBStore (stills, backdrops, posters, More Like This, cast, trailers)",
                            file: "TMDBError.swift", kind: .service),
                APIConsumer(name: "EpisodeThumbnail", file: "TMDBError.swift", kind: .swiftUI),
            ],
            legacyDefaultsKey: "tmdb.apiKey"),
        APIProvider(
            id: .gemini, displayName: "Gemini", symbol: "sparkles",
            aliases: ["gemini", "google-ai", "googleAI", "geminiApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://aistudio.google.com/apikey"),
            howToGet: "Google AI Studio → Get API key. Sent in the x-goog-api-key header.",
            validation: .free,
            consumers: [
                APIConsumer(name: "GeminiClient", file: "GeminiClient.swift", kind: .service),
                APIConsumer(name: "GeminiSettings", file: "GeminiKeychain.swift", kind: .service),
            ],
            legacyDefaultsKey: nil,
            legacyKeychain: LegacyKeychainItem(service: "gemini.api", account: "apiKey")),
        APIProvider(
            id: .freeAI, displayName: "Free.ai", symbol: "wand.and.stars",
            aliases: ["freeai", "free.ai", "free-ai", "freeAIApiKey"], isSecret: true, management: .keyed,
            docsURL: URL(string: "https://free.ai/api/"),
            howToGet: "free.ai/api → create a key (starts with sk-free-). Sent as a Bearer header.",
            validation: .unavailable("Free.ai's docs don't name a free key check. Run a request to test it."),
            consumers: [
                APIConsumer(name: "FreeAIEngine", file: "FreeAIError.swift", kind: .service),
            ],
            legacyDefaultsKey: nil,
            legacyKeychain: LegacyKeychainItem(service: "ai.free.engine", account: "api-key")),
        APIProvider(
            id: .cloudflareWorkers, displayName: "Cloudflare Workers", symbol: "bolt.horizontal.circle",
            aliases: ["cloudflareWorkers", "cf-workers", "workersToken", "CLOUDFLARE_API_TOKEN", "cloudflareApiToken"],
            isSecret: true, management: .keyed,
            docsURL: URL(string: "https://dash.cloudflare.com/profile/api-tokens"),
            howToGet: "Cloudflare dashboard › My Profile › API Tokens › Create Custom Token. Account › Workers Scripts › Edit (Read only lists them). Add Workers KV Storage › Read to pick a KV namespace, and Account Settings › Read to find the account by itself. Separate from the R2 sign-in token.",
            validation: .free,
            consumers: [
                APIConsumer(name: "Cloudflare Workers", file: "CFWorkersView.swift", kind: .swiftUI),
                APIConsumer(name: "CFWorkersAPI", file: "CFWorkersAPI.swift", kind: .service),
            ],
            legacyDefaultsKey: nil),
        APIProvider(
            id: .edgePush, displayName: "Edge Push", symbol: "bolt.horizontal",
            aliases: ["edgepush", "edge-push", "uploadToken", "UPLOAD_TOKEN"], isSecret: true, management: .keyed,
            docsURL: nil,
            howToGet: "Your Worker's UPLOAD_TOKEN secret. Unlocking Admin in Menu → Edge Push saves it here. Sent as the X-Auth-Token header.",
            validation: .free,
            consumers: [
                APIConsumer(name: "Edge Push", file: "EdgePushView.swift", kind: .swiftUI),
                APIConsumer(name: "Edge Push Admin", file: "EdgeAdminView.swift", kind: .swiftUI),
                APIConsumer(name: "EdgePushViewModel", file: "EdgePushViewModel.swift", kind: .service),
            ],
            legacyDefaultsKey: nil),
        APIProvider(
            id: .github, displayName: "GitHub", symbol: "chevron.left.forwardslash.chevron.right",
            aliases: ["github", "gh"], isSecret: true,
            management: .external("Managed in Menu → GitHub → Accounts (several accounts, one active)."),
            docsURL: URL(string: "https://github.com/settings/tokens"),
            howToGet: "Add a personal access token in the GitHub tool. Test checks the active account.",
            validation: .free,
            consumers: [
                APIConsumer(name: "GitHub tool", file: "GitHubUploaderView.swift", kind: .swiftUI),
                APIConsumer(name: "GitHubAccountStore", file: "GitHubAccount.swift", kind: .service),
            ],
            legacyDefaultsKey: nil,
            external: APIExternalSource(
                isSignedIn: { !GitHubTokenStore.loadAccounts().isEmpty },
                secrets: { GitHubTokenStore.allTokens() })),
    ]

    static func provider(_ id: APIProviderID) -> APIProvider? { all.first { $0.id == id } }

    static var keyed: [APIProvider] { all.filter(\.isKeyed) }

    static func name(_ id: APIProviderID) -> String { provider(id)?.displayName ?? id.rawValue }

    /// Maps a keys.json name (id or alias, case-insensitive) to a known provider id.
    /// Unknown names map to themselves so newer files round-trip.
    static func resolve(name: String) -> APIProviderID {
        let n = name.lowercased()
        for p in all where p.id.rawValue.lowercased() == n || p.aliases.contains(where: { $0.lowercased() == n }) {
            return p.id
        }
        return APIProviderID(name)
    }
}

// MARK: - Reverse Image Search key needs

nonisolated extension ReverseSearchProvider {
    /// Keys a search with this source needs (ImgBB hosts the image for the two keyed sources).
    var requiredKeys: [APIProviderID] {
        switch self {
        case .yandex:       return []
        case .openWebNinja: return [.imgbb, .openWebNinja]
        case .serpApi:      return [.imgbb, .serpApi]
        }
    }
}
