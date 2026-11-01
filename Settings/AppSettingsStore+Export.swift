//
//  Payload.swift
//  Grim
//
//  Created by rs on 11/10/2026.
//


//
//  AppSettingsStore+Export.swift
//

import UIKit

extension AppSettingsStore {
    /// Writes current settings to a temp `settings.json` and returns its URL.
    /// ⚠️ Keys below must match whatever `importSettings(fromLocalFile:)` decodes —
    /// adjust `Payload` to your real import schema (if the store already has an
    /// exportable/Codable model, use it here instead).
    @MainActor
    func exportSettings() async throws -> URL {
        struct Payload: Encodable {
            let userName: String
            let showBackgroundOnGameHub: Bool
            let profileImage: String?
            let backgroundImage: String?
        }

        let payload = Payload(
            userName: userName,
            showBackgroundOnGameHub: showBackgroundOnGameHub,
            profileImage: profileImage?.pngData()?.base64EncodedString(),
            backgroundImage: backgroundImage?.jpegData(compressionQuality: 0.9)?.base64EncodedString()
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settings.json")
        try data.write(to: url, options: .atomic)
        return url
    }
}
