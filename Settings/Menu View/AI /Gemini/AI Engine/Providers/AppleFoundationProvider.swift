//
//  AppleFoundationProvider.swift
//  Providers — Apple's on-device Foundation Models (free, private, offline-capable).
//
//  Needs iOS 26+ on an Apple Intelligence device with Apple Intelligence turned on. Grim's
//  deployment target stays at iOS 17: everything is behind `canImport` and `#available`.
//  The on-device model has a small context window, so the evidence budget is reduced.
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

final class AppleFoundationProvider: AIProvider, @unchecked Sendable {
    let id: AIProviderID = .appleFoundation
    var evidenceBudgetChars: Int { 6_000 }

    func availability() async -> AIProviderAvailability {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                return .unsupported(Self.describe(reason))
            @unknown default:
                return .unsupported("Apple Intelligence is unavailable.")
            }
        }
        #endif
        return .unsupported("Requires iOS 26 with Apple Intelligence.")
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static func describe(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:            return "This device doesn’t support Apple Intelligence."
        case .appleIntelligenceNotEnabled:  return "Turn on Apple Intelligence in Settings."
        case .modelNotReady:                return "Apple Intelligence is still downloading."
        @unknown default:                   return "Apple Intelligence is unavailable."
        }
    }
    #endif

    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                #if canImport(FoundationModels)
                if #available(iOS 26.0, macOS 26.0, *) {
                    do {
                        let session = LanguageModelSession(instructions: request.systemPrompt)
                        let messages = request.normalizedMessages
                        // Earlier turns go in as plain context; the last user message is the prompt.
                        let earlier = messages.dropLast().suffix(6).map {
                            "\($0.role == .user ? "User" : "Assistant"): \(String($0.text.prefix(800)))"
                        }
                        let last = messages.last?.text ?? ""
                        let prompt = earlier.isEmpty ? last : "Earlier conversation:\n" + earlier.joined(separator: "\n") + "\n\n" + last
                        var sent = ""
                        // Each element is a snapshot of the whole response so far.
                        for try await snapshot in session.streamResponse(to: prompt) {
                            let full = snapshot.content
                            if full.hasPrefix(sent) {
                                let delta = String(full.dropFirst(sent.count))
                                if !delta.isEmpty { continuation.yield(.text(delta)) }
                            } else {
                                continuation.yield(.text(full))
                            }
                            sent = full
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                    return
                }
                #endif
                continuation.finish(throwing: AIProviderError.unsupported("Requires iOS 26 with Apple Intelligence."))
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
