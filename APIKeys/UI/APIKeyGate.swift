//
//  APIKeyGate.swift
//  Grim · API Keys
//
//  SwiftUI auto-fill surface.
//    @APIKey(.serpApi) var serp        → APIKeyStatus, updates live; `$serp.withKey { … }` runs a call
//    .apiKeyGate(.imgbb, .serpApi)     → shows the content when every key is there, otherwise an
//                                        inline "Add key" card that opens API Manager on that provider.
//  Views never show a key text field when a key is available.
//

import SwiftUI

@propertyWrapper
struct APIKey: DynamicProperty {
    let id: APIProviderID
    init(_ id: APIProviderID) { self.id = id }

    @MainActor var wrappedValue: APIKeyStatus { APIKeyStatusCenter.shared.status(id) }
    var projectedValue: APIKeyHandle { APIKeyHandle(id: id) }
}

struct APIKeyHandle: Sendable {
    let id: APIProviderID

    func resolve() async -> APISecret? { await APIKeyResolver.shared.key(for: id) }

    func withKey<T: Sendable>(_ body: @Sendable (APISecret) async throws -> T) async throws -> T {
        try await APIKeyResolver.shared.withKey(id, body)
    }
}

extension View {
    /// Replaces the content with an "Add key" card while any of `ids` is missing.
    func apiKeyGate(_ ids: APIProviderID...) -> some View { modifier(APIKeyGateModifier(ids: ids)) }
}

private struct APIKeyGateModifier: ViewModifier {
    let ids: [APIProviderID]
    @State private var request: APIManagerRequest?

    func body(content: Content) -> some View {
        let missing = APIKeyStatusCenter.shared.missing(ids)
        Group {
            if missing.isEmpty {
                content
            } else {
                APIKeyMissingCard(missing: missing) { request = APIManagerRequest(provider: $0) }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $request) { r in APIManagerSheet(initial: r.provider) }
    }
}

/// "Add your SerpApi key" card in the shared Settings style.
struct APIKeyMissingCard: View {
    let missing: [APIProviderID]
    let onAdd: (APIProviderID) -> Void
    @Environment(\.menuTokens) private var tokens

    private var names: String { APIKeyUIText.list(missing.map(APIProviderRegistry.name)) }

    var body: some View {
        VStack(spacing: 14) {
            SettingsIconBadge(icon: "key.fill")
            Text("Add your \(names) key\(missing.count == 1 ? "" : "s")")
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
                .multilineTextAlignment(.center)
            Text("Keys sync from R2 automatically. Add or override one in API Manager.")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if let first = missing.first { onAdd(first) }
            } label: {
                Text("Open API Manager")
                    .font(tokens.typography.title)
                    .foregroundColor(.white)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Capsule().fill(AccentThemeManager.shared.current.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(tokens.spacing.cardPadding)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

enum APIKeyUIText {
    /// "ImgBB", "ImgBB and SerpApi", "A, B and C".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}
