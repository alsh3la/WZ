import Foundation

/// Stremio addon manifest (the parts the engine uses). Decoding is deliberately forgiving:
/// real-world manifests vary a lot.
public struct AddonManifest: Decodable, Sendable {

    public struct ResourceSpec: Decodable, Sendable {
        public let name: String
        public let types: [String]?
        public let idPrefixes: [String]?

        private struct Object: Decodable {
            let name: String
            let types: [String]?
            let idPrefixes: [String]?
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) {
                name = s; types = nil; idPrefixes = nil
            } else {
                let o = try c.decode(Object.self)
                name = o.name; types = o.types; idPrefixes = o.idPrefixes
            }
        }
    }

    public struct Catalog: Decodable, Sendable {
        public struct Extra: Decodable, Sendable {
            public let name: String
            public let isRequired: Bool?
            public let options: [String]?
        }
        public let type: String
        public let id: String
        public let name: String?
        public let extra: [Extra]?
        public let extraRequired: [String]?   // legacy form
        public let extraSupported: [String]?  // legacy form

        public var supportedExtras: Set<String> {
            Set((extra ?? []).map(\.name) + (extraSupported ?? []))
        }
        public var requiredExtras: Set<String> {
            Set((extra ?? []).filter { $0.isRequired == true }.map(\.name) + (extraRequired ?? []))
        }
        public var supportsSearch: Bool { supportedExtras.contains("search") }
        public var supportsSkip: Bool { supportedExtras.contains("skip") }
        /// Can be listed without any query (search-only or genre-required catalogs cannot).
        public var isBrowsable: Bool { requiredExtras.isEmpty }
        public var genres: [String] { extra?.first(where: { $0.name == "genre" })?.options ?? [] }
    }

    public struct BehaviorHints: Decodable, Sendable {
        public let configurable: Bool?
        public let configurationRequired: Bool?
        public let adult: Bool?
    }

    public let id: String
    public let name: String
    public let version: String?
    public let description: String?
    public let logo: String?
    public let types: [String]?
    public let idPrefixes: [String]?
    public let resources: [ResourceSpec]
    public let catalogs: [Catalog]?
    public let behaviorHints: BehaviorHints?

    /// Does this addon serve `resource` for this media type and id? (Stremio's matching rules.)
    public func supports(_ resource: String, type: String, id itemID: String) -> Bool {
        for r in resources where r.name == resource {
            let types = r.types ?? self.types ?? []
            if !types.isEmpty, !types.contains(type) { continue }
            let prefixes = r.idPrefixes ?? idPrefixes
            if let prefixes, !prefixes.isEmpty, !prefixes.contains(where: { itemID.hasPrefix($0) }) { continue }
            return true
        }
        return false
    }

    /// Stremio convention: the configuration page sits next to the manifest (`…/manifest.json` -> `…/configure`).
    public static func configurePage(for manifestURL: URL) -> URL {
        manifestURL.deletingLastPathComponent().appendingPathComponent("configure")
    }
}

/// What the app shows in an "installed addons" list.
/// Health of an add-on as seen by recent requests (not a ping).
public enum AddonStatus: Sendable, Hashable { case unknown, ok, slow, unreachable }

public struct AddonInfo: Identifiable, Hashable, Sendable {
    public let id: String            // manifest id once loaded, else the manifest URL
    public let name: String
    public let version: String?
    public let description: String?
    public let logo: URL?
    public let manifestURL: URL
    public let enabled: Bool
    public let isLoaded: Bool
    public let resources: [String]
    public let types: [String]
    public var status: AddonStatus = .unknown
    /// The manifest says it has a configuration page (`behaviorHints.configurable` / `configurationRequired`).
    public var configurable = false
}

/// One browsable/searchable catalog of one addon.
public struct CatalogRef: Identifiable, Hashable, Sendable {
    public var id: String { "\(addonID)|\(type)|\(catalogID)" }
    public let addonID: String
    public let addonName: String
    public let type: String
    public let catalogID: String
    public let title: String
    public let supportsSearch: Bool
    public let supportsSkip: Bool
    public let genres: [String]
}
