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

import Foundation
import Security

enum GeminiKeychain {
    private static let service = "gemini.api"
    private static let account = "apiKey"

    static func load() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                         kSecAttrAccount as String: account, kSecValueData as String: Data(key.utf8),
                                         // Not in backups, not on other devices, readable once the phone was unlocked after boot.
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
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
        hasKey = !(GeminiKeychain.load() ?? "").isEmpty
    }

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        hasKey = GeminiKeychain.save(trimmed)
    }

    func removeKey() {
        GeminiKeychain.delete()
        hasKey = false
        availableModels = []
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
