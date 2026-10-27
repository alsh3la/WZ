//
//  GeminiSavedChat.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiChatStore.swift
//  Gemini engine — local chat history (JSON in Application Support, never leaves the device).
//
//  One file holds every saved chat. GeminiChatModel upserts the current chat after each turn
//  and restores the most recent one on launch.
//

import Foundation

struct GeminiSavedChat: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var updated: Date
    var messages: [GeminiChatModel.Message]
    /// The exact request history (incl. tool calls / results), so a resumed chat continues with full context.
    var history: [GeminiContent]

    var promptCount: Int { messages.filter { $0.role == .user }.count }
}

enum GeminiChatStore {
    static let maxChats = 50

    private static let queue = DispatchQueue(label: "gemini.chats.io", qos: .utility)

    private static var fileURL: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("GeminiChats.json")
    }

    static func load() -> [GeminiSavedChat] {
        guard let data = try? Data(contentsOf: fileURL),
              let chats = try? JSONDecoder().decode([GeminiSavedChat].self, from: data) else { return [] }
        return chats.sorted { $0.updated > $1.updated }
    }

    static func save(_ chats: [GeminiSavedChat]) {
        guard let data = try? JSONEncoder().encode(chats) else { return }
        let url = fileURL
        queue.async {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }
}