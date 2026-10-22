import Foundation

// MARK: - Public models

public struct CatalogItem: Identifiable, Hashable, Sendable {
    /// Unique across addons.
    public var id: String { "\(addonID)|\(type)|\(itemID)" }
    /// The addon's own id for this item (what you pass to `detail`).
    public let itemID: String
    public let type: String            // "series", "movie", ...
    public let name: String
    public let poster: URL?
    public let addonID: String
    public let addonName: String
}

public struct Episode: Identifiable, Hashable, Sendable {
    /// The video id: pass it (with `type`) to the stream endpoints.
    public let id: String
    public let mediaID: String
    public let type: String
    public let title: String
    public let season: Int
    public let number: Int
    public let thumbnail: URL?
    public let overview: String?
}

public struct MediaDetail: Identifiable, Hashable, Sendable {
    public var id: String { "\(addonID)|\(type)|\(itemID)" }
    public let itemID: String
    public let type: String
    public let name: String
    public let overview: String
    public let poster: URL?
    public let background: URL?
    public let genres: [String]
    public let releaseInfo: String?
    /// Ascending (specials last). A movie, or a series without a video list, gets one synthetic entry.
    public let episodes: [Episode]
    public let addonID: String
}

public struct Subtitle: Identifiable, Hashable, Sendable {
    public var id: String { url.absoluteString }
    public let language: String
    public let url: URL

    /// "English" for "en" / "eng"; the raw code when the system doesn't know it.
    public var displayLanguage: String {
        let code = language.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty, code.lowercased() != "und" else { return "Unknown" }
        return Locale.current.localizedString(forLanguageCode: code.lowercased())?.capitalized ?? code.uppercased()
    }
}

public struct StreamSource: Identifiable, Hashable, Sendable {
    public enum Kind: Int, Sendable {
        /// File served straight from its host.
        case direct = 0
        /// HLS playlist.
        case hls = 1
        /// Relayed by the addon's own Worker (/hls/...): works, but costs the Worker a request per chunk.
        case relayed = 2
    }

    public var id: String { url.absoluteString }
    public let addonID: String
    public let addonName: String
    /// Short label, e.g. "Cdnplus" (first line of the stream's title).
    public let server: String
    /// The stream's full multi-line description, if the addon provides one.
    public let detail: String?
    public let kind: Kind
    public let url: URL
    /// Request headers the addon says the player must send (`behaviorHints.proxyHeaders.request`).
    public let headers: [String: String]
    public let subtitles: [Subtitle]
    /// Vertical resolution parsed from the title (720, 1080, 2160...), if present.
    public let quality: Int?
    /// False for containers AVPlayer cannot play (mkv, avi, webm...).
    public let avFriendly: Bool
    /// Audio the add-on advertises in the stream's title / description (languages, Dual Audio, 5.1...), if any.
    public let audio: String?
    /// True when it came from a plugin (Add-ons > Plugins). Kept out of the normal source list.
    public var isPlugin = false

    public var healthKey: String { "\(addonID)|\(server)" }
}

public enum AddonError: LocalizedError {
    case badURL
    case http(Int)
    case notFound
    case noStreams
    case allSourcesFailed
    case notAnAddon
    case needsConfiguration(String)
    case invalidManifest(String)
    case alreadyInstalled

    public var errorDescription: String? {
        switch self {
        case .badURL: return "That isn't a valid URL."
        case .http(let code): return "The server returned HTTP \(code)."
        case .notFound: return "Nothing found."
        case .noStreams: return "No playable streams for this title."
        case .allSourcesFailed: return "Every server failed to start."
        case .notAnAddon: return "That URL doesn't look like a Stremio addon manifest."
        case .needsConfiguration(let name):
            return "\(name) needs configuring first. Open its page, configure it, then paste the configured manifest URL."
        case .invalidManifest(let why): return "Invalid addon manifest: \(why)"
        case .alreadyInstalled: return "That add-on is already installed."
        }
    }
}

extension URL {
    /// Lenient: empty or malformed strings become nil.
    static func lenient(_ s: String?) -> URL? {
        guard let s, !s.isEmpty else { return nil }
        return URL(string: s)
    }

    /// Like `lenient`, but upgrades http:// to https:// (ATS blocks cleartext). Images only.
    static func lenientSecure(_ s: String?) -> URL? {
        guard let u = lenient(s) else { return nil }
        guard u.scheme?.lowercased() == "http",
              var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        c.scheme = "https"
        return c.url ?? u
    }
}
