//
//  AIProviderManager.swift
//  AI core — registry of reasoning providers and the user's selection.
//
//  Selection is stored in UserDefaults ("ai.provider"). Gemini stays the default, so existing
//  behaviour is unchanged until the user picks something else. In free-plan mode, paid
//  providers report .disabledByFreePlan and the chat falls back to Gemini with a note.
//

import Foundation
import SwiftUI

@MainActor
final class AIProviderManager: ObservableObject {
    static let shared = AIProviderManager()

    @Published var selectedID: AIProviderID { didSet { UserDefaults.standard.set(selectedID.rawValue, forKey: Self.key) } }
    @Published private(set) var availability: [AIProviderID: AIProviderAvailability] = [:]

    private static let key = "ai.provider"
    private let providers: [AIProviderID: AIProvider]

    init(providers: [AIProvider]? = nil) {
        let list: [AIProvider] = providers ?? [GeminiProvider(), OpenAIProvider(), ClaudeProvider(), AppleFoundationProvider()]
        self.providers = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        selectedID = AIProviderID(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .gemini
    }

    func provider(_ id: AIProviderID) -> AIProvider? { providers[id] }

    var selected: AIProvider? { providers[selectedID] }

    /// Re-checks every provider (call when Settings opens or keys change).
    func refreshAvailability() async {
        var out: [AIProviderID: AIProviderAvailability] = [:]
        for (id, p) in providers { out[id] = await p.availability() }
        availability = out
    }

    /// The provider to use now: the selection if it is available, otherwise Gemini.
    /// `fallbackNote` explains a fallback so the UI can say so instead of switching silently.
    func resolve() async -> (provider: AIProvider?, fallbackNote: String?) {
        guard let chosen = selected else { return (providers[.gemini], nil) }
        let state = await chosen.availability()
        availability[chosen.id] = state
        if state.isAvailable || chosen.id == .gemini { return (chosen, nil) }
        return (providers[.gemini], "\(chosen.displayName) isn’t available (\(state.explanation)), so Gemini answered.")
    }
}
