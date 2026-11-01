//
//  AppGroupResolver.swift
//  Grim
//
//  Created by rs on 31/10/2026.
//


//
//  AppGroupResolver.swift
//  Grim
//
//  Created by rs on on 31/10/2026.
//
import Foundation

/// Resolves the real App Group identifier from the app's own embedded
/// provisioning profile, instead of trusting a hardcoded string literal.
///
/// Why this exists: SideStore/AltStore rewrite bundle IDs *and* App Group
/// entitlement values at resign time, appending a team-specific suffix
/// (e.g. "group.com.RS.BH.shared" -> "group.com.RS.BH.2L8A4UQ99S.shared")
/// so multiple free-account users can sideload the same app without their
/// App Groups colliding in Apple's namespace. A literal string baked in at
/// compile time will silently stop matching the actual signed entitlement
/// the moment the suffix changes (new device, new Apple ID, profile
/// refresh, etc). Reading it back out of the provisioning profile at
/// runtime makes the app self-correcting regardless of what suffix (if
/// any) got applied.
///
/// On App Store / TestFlight builds, and in the Simulator, there is no
/// embedded.mobileprovision, so this returns `nil`. Always fall back to your
/// literal (see AppGroup.swift) — never call this bare.
enum AppGroupResolver {

    /// Cached after first resolution since the profile doesn't change
    /// during a single app run.
    nonisolated(unsafe) private static var cached: String?

    /// Returns the first App Group identifier found in the running app's
    /// own embedded.mobileprovision entitlements, or `nil` if none could
    /// be resolved (e.g. entitlements are only in a `.entitlements` file
    /// with no embedded profile at all, which can happen for certain
    /// device-signed debug builds — in that case fall back to your known
    /// literal).
    static func resolvedAppGroupID(preferring hint: String? = nil) -> String? {
        if let cached { return cached }
        guard let entitlements = readEmbeddedEntitlements() else { return nil }
        guard let groups = entitlements["com.apple.security.application-groups"] as? [String],
              !groups.isEmpty else { return nil }

        let resolved = bestMatch(in: groups, for: hint) ?? groups[0]
        cached = resolved
        return resolved
    }

    /// Picks the registered group that corresponds to `hint` (your original
    /// literal, e.g. "group.com.RS.BH.shared").
    ///
    /// SideStore's suffix isn't always *appended* at the end — it's inserted
    /// as a whole path component before the last one:
    ///   group.com.RS.BH.shared  ->  group.com.RS.BH.2L8A4UQ99S.shared
    /// A plain `contains(hint)` check fails here, because the contiguous
    /// substring "BH.shared" no longer exists once "2L8A4UQ99S" is spliced
    /// in between. Matching on "starts with everything before the last
    /// component" AND "ends with the last component" survives that
    /// insertion regardless of what the inserted suffix actually is.
    private static func bestMatch(in groups: [String], for hint: String?) -> String? {
        guard let hint else { return nil }
        let stripped = hint.replacingOccurrences(of: "group.", with: "")
        let parts = stripped.split(separator: ".")
        guard let lastPart = parts.last else {
            return groups.first(where: { $0.contains(stripped) })
        }

        if parts.count >= 2 {
            let prefix = parts.dropLast().joined(separator: ".")
            if let match = groups.first(where: { $0.contains(prefix) && $0.hasSuffix(String(lastPart)) }) {
                return match
            }
        }

        // Fall back to the original substring check in case the suffix
        // scheme is a simple append rather than a mid-string insertion.
        return groups.first(where: { $0.contains(stripped) })
    }

    /// Extracts the embedded plist out of embedded.mobileprovision.
    /// The file is a signed CMS blob, but the plist payload is plain XML
    /// sitting inside it — no crypto verification needed just to read it,
    /// since we only want the entitlements dict our own app was signed
    /// with, which iOS already validated at install time.
    private static func readEmbeddedEntitlements() -> [String: Any]? {
        guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: profileURL),
              let text = String(data: data, encoding: .isoLatin1) else { return nil }
        guard let startRange = text.range(of: "<?xml"),
              let endRange = text.range(of: "</plist>") else { return nil }
        let plistString = String(text[startRange.lowerBound..<endRange.upperBound])
        guard let plistData = plistString.data(using: .isoLatin1),
              let profilePlist = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil
              ) as? [String: Any],
              let entitlements = profilePlist["Entitlements"] as? [String: Any]
        else { return nil }
        return entitlements
    }
}
