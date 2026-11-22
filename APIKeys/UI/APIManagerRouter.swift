//
//  APIManagerRouter.swift
//  Grim · API Keys
//
//  Opens API Manager from anywhere. MainAppView presents `request` as a sheet; gates and
//  UIKit screens present locally instead (a root sheet can't appear over another modal).
//

import SwiftUI
import Observation

struct APIManagerRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let provider: APIProviderID?
}

@Observable @MainActor
final class APIManagerRouter {
    static let shared = APIManagerRouter()
    var request: APIManagerRequest?
    private init() {}

    func open(_ provider: APIProviderID? = nil) { request = APIManagerRequest(provider: provider) }
}

/// API Manager in its own NavigationStack with a Done button, for sheets.
struct APIManagerSheet: View {
    let initial: APIProviderID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            APIManagerView(initial: initial)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.fontWeight(.semibold)
                    }
                }
        }
        .menuTokens(DefaultMenuTokens())
        .preferredColorScheme(.dark)
        .tint(AccentThemeManager.shared.current.accent)
    }
}
