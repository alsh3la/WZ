//
//  AIRequest.swift
//  AI core — provider-neutral request types.
//
//  Providers only reason. Retrieval and verification happen before the request is built
//  (LiveIntelligenceEngine → AIContextBuilder), so no provider duplicates that logic.
//

import Foundation

enum AIRole: String, Codable, Sendable {
    case user
    case assistant
}

struct AIMessage: Codable, Equatable, Sendable {
    var role: AIRole
    var text: String

    static func user(_ text: String) -> AIMessage { AIMessage(role: .user, text: text) }
    static func assistant(_ text: String) -> AIMessage { AIMessage(role: .assistant, text: text) }
}

struct AIRequest: Sendable {
    /// Trusted instructions only (Grim's prompt, user rules, AIContextBuilder.systemAddendum).
    /// Retrieved web content never goes here.
    var systemPrompt: String
    /// Conversation, oldest first. The last message is the user's question; AIContextBuilder has
    /// already put the untrusted evidence block into it, clearly delimited.
    var messages: [AIMessage]
    /// Nil = the provider's configured model.
    var model: String?
    var temperature: Double?
    var maxOutputTokens: Int?

    init(systemPrompt: String, messages: [AIMessage], model: String? = nil,
         temperature: Double? = nil, maxOutputTokens: Int? = nil) {
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.model = model
        self.temperature = temperature
        self.maxOutputTokens = maxOutputTokens
    }

    /// Most APIs want strictly alternating turns starting with the user: merge neighbours with the same role.
    var normalizedMessages: [AIMessage] {
        var out: [AIMessage] = []
        for m in messages where !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let last = out.last, last.role == m.role {
                out[out.count - 1].text = last.text + "\n\n" + m.text
            } else {
                out.append(m)
            }
        }
        while out.first?.role == .assistant { out.removeFirst() }
        return out
    }
}
