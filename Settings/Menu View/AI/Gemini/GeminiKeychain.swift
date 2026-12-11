//
//  GeminiKeychain.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiSettings.swift
//  Gemini engine — API key (Keychain) and preferences (UserDefaults)
//
//  The key now lives in API Manager (provider .gemini): local override > keys.json on R2 >
//  the old "gemini.api" Keychain item (migration only). GeminiKeychain keeps its API so every
//  caller keeps compiling: load() reads APIKeySnapshot, save()/delete() write the local override.
//

import Foundation

enum GeminiKeychain {
    /// The key API Manager resolves for Gemini (nil when there is none).
    static func load() -> String? { APIKeySnapshot.secret(.gemini)?.reveal() }

    /// Saves a local override (Keychain, this device only). Returns false when the write failed.
    @discardableResult
    static func save(_ key: String) -> Bool {
        (try? APIKeyResolver.setOverrideNow(.gemini, value: key)) != nil
    }

    /// Clears the local override. A key from keys.json on R2 still applies afterwards.
    static func delete() {
        try? APIKeyResolver.setOverrideNow(.gemini, value: nil)
    }
}

@MainActor
final class GeminiSettings: ObservableObject {
    static let shared = GeminiSettings()

    @Published var model: String { didSet { d.set(model, forKey: "gemini.model") } }
    @Published var temperature: Double { didSet { d.set(temperature, forKey: "gemini.temperature") } }
    @Published var sendDocumentByDefault: Bool { didSet { d.set(sendDocumentByDefault, forKey: "gemini.sendDoc") } }
    @Published var translateTarget: String { didSet { d.set(translateTarget, forKey: "gemini.translateTarget") } }
    /// 0 turns thinking off on models that allow it (faster, cheaper); nil leaves the model's default.
    @Published var thinkingBudget: Int? { didSet { d.set(thinkingBudget ?? -1, forKey: "gemini.thinking") } }
    @Published private(set) var hasKey: Bool
    @Published private(set) var availableModels: [GeminiModelInfo] = []
    @Published private(set) var loadingModels = false
    @Published private(set) var modelsError: String?

    private let d = UserDefaults.standard

    private init() {
        model = d.string(forKey: "gemini.model") ?? "gemini-flash-latest"
        temperature = d.object(forKey: "gemini.temperature") as? Double ?? 0.7
        sendDocumentByDefault = d.object(forKey: "gemini.sendDoc") as? Bool ?? true
        translateTarget = d.string(forKey: "gemini.translateTarget") ?? "English"
        let budget = d.object(forKey: "gemini.thinking") as? Int ?? -1
        thinkingBudget = budget < 0 ? nil : budget
        hasKey = GeminiKeychain.load() != nil
        keyTask = Task { [weak self] in
            for await event in APIKeyEvents.shared.subscribe() {
                guard case .keysChanged = event, let self else { continue }
                let now = GeminiKeychain.load() != nil
                if now != self.hasKey {
                    self.hasKey = now
                    if !now { self.availableModels = [] }
                }
            }
        }
    }

    private var keyTask: Task<Void, Never>?

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if GeminiKeychain.save(trimmed) { hasKey = true }
    }

    /// Removes the local override. If keys.json has a Gemini key, that one is used again.
    func removeKey() {
        GeminiKeychain.delete()
        hasKey = GeminiKeychain.load() != nil
        if !hasKey { availableModels = [] }
    }

    func refreshModels(backend: GeminiBackend? = nil) async {
        loadingModels = true
        modelsError = nil
        defer { loadingModels = false }
        let client = backend ?? GeminiClient(apiKey: { GeminiKeychain.load() })
        do {
            availableModels = GeminiModelCatalog.chatModels(try await client.listModels())
        } catch {
            modelsError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
