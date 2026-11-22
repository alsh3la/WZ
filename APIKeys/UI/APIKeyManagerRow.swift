//
//  APIKeyManagerRow.swift
//  Grim · API Keys
//
//  Drop-in replacement for an old key text field (OD-21): shows the provider's status and opens
//  API Manager on that provider. Never shows or edits the value itself.
//
//    APIKeyManagerRow(.omdb)                    // card screens (MenuGroupedSection / SettingsRow look)
//    APIKeyManagerRow(.tmdb, style: .form)      // inside a SwiftUI Form / List
//
//  UIKit: APIKeyUIKitBinder.presentManager(for: .omdb, from: self) and statusText(.omdb).
//

import SwiftUI

struct APIKeyManagerRow: View {
    enum Style { case settings, form }

    let id: APIProviderID
    var style: Style = .settings

    @State private var request: APIManagerRequest?
    @Environment(\.menuTokens) private var tokens

    init(_ id: APIProviderID, style: Style = .settings) {
        self.id = id
        self.style = style
    }

    private var center: APIKeyStatusCenter { .shared }
    private var provider: APIProvider? { APIProviderRegistry.provider(id) }
    private var name: String { APIProviderRegistry.name(id) }
    private var status: APIKeyStatus { center.status(id) }

    private var subtitle: String {
        status.isUsable ? "Managed in API Manager" : "Add it in API Manager"
    }

    var body: some View {
        Group {
            if style == .settings {
                Button { open() } label: { label }.buttonStyle(PressableRowStyle())
            } else {
                Button { open() } label: { label }.buttonStyle(.plain)
            }
        }
        .sheet(item: $request) { r in APIManagerSheet(initial: r.provider) }
        .accessibilityLabel("\(name) key, \(status.label). Opens API Manager.")
    }

    private func open() { request = APIManagerRequest(provider: id) }

    @ViewBuilder private var label: some View {
        switch style {
        case .settings:
            SettingsRow(icon: provider?.symbol ?? "key.fill", title: "\(name) Key",
                        subtitle: subtitle, value: status.label)
        case .form:
            HStack(spacing: 12) {
                Image(systemName: provider?.symbol ?? "key.fill")
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) Key")
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(status.label)
                    .font(.subheadline)
                    .foregroundStyle(status.needsAttention ? tokens.colors.destructive : Color.secondary)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
    }
}
