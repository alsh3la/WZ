//
//  FreeAISettings.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  FreeAIChatModel.swift
//  Free.ai engine — the conversation: history, streaming, errors, saved chats, settings.
//
//  Same shape as GeminiChatModel, but talks to FreeAIEngine (https://api.free.ai).
//  One shared instance, so the chat survives closing the screen and switching tabs.
//

import Foundation
import SwiftUI
import PDFKit

// MARK: - Settings

@MainActor
final class FreeAISettings: ObservableObject {
    static let shared = FreeAISettings()

    static let defaultSystemPrompt = "You are the assistant built into RS Infinity, an iOS app with a browser, media library, music player, file manager and download manager. Reply in the language the user writes in. Be concise and direct; use Markdown sparingly."

    /// A few good starting points; the full catalogue comes from GET /v1/models.
    static let presets = ["qwen7b", "openai/gpt-4o-mini", "anthropic/claude-sonnet-4", "deepseek/deepseek-chat"]

    private let defaults = UserDefaults.standard

    @Published var model: String { didSet { defaults.set(model, forKey: "freeai.model") } }
    @Published var temperature: Double { didSet { defaults.set(temperature, forKey: "freeai.temperature") } }
    @Published var sendDocumentByDefault: Bool { didSet { defaults.set(sendDocumentByDefault, forKey: "freeai.sendDocument") } }
    @Published var translateTarget: String { didSet { defaults.set(translateTarget, forKey: "freeai.translateTarget") } }
    @Published var systemPrompt: String { didSet { defaults.set(systemPrompt, forKey: "freeai.systemPrompt") } }

    @Published private(set) var hasKey: Bool
    @Published private(set) var availableModels: [FreeAIModel] = []
    @Published private(set) var isRefreshing = false

    init() {
        model = defaults.string(forKey: "freeai.model") ?? FreeAIEngine.defaultChatModel
        temperature = defaults.object(forKey: "freeai.temperature") as? Double ?? 0.7
        sendDocumentByDefault = defaults.object(forKey: "freeai.sendDocument") as? Bool ?? true
        translateTarget = defaults.string(forKey: "freeai.translateTarget") ?? "English"
        systemPrompt = defaults.string(forKey: "freeai.systemPrompt") ?? Self.defaultSystemPrompt
        hasKey = (FreeAIKeyStore.load() ?? "").isEmpty == false
    }

    func saveKey(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        hasKey = true
        Task { await FreeAIEngine.shared.setAPIKey(key) }
    }

    func removeKey() {
        hasKey = false
        availableModels = []
        Task { await FreeAIEngine.shared.clearAPIKey() }
    }

    func resetSystemPrompt() { systemPrompt = Self.defaultSystemPrompt }

    func refreshModels() async {
        guard hasKey, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if let list = try? await FreeAIEngine.shared.models() {
            availableModels = list.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
        }
    }
}

// MARK: - Usage (local request counter)

@MainActor
final class FreeAIUsageTracker: ObservableObject {
    static let shared = FreeAIUsageTracker()

    @Published private(set) var requestsToday = 0
    private let defaults = UserDefaults.standard

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    init() { refresh() }

    func refresh() {
        requestsToday = defaults.string(forKey: "freeai.usage.day") == Self.today
            ? defaults.integer(forKey: "freeai.usage.count") : 0
    }

    func noteRequest() {
        refresh()
        requestsToday += 1
        defaults.set(Self.today, forKey: "freeai.usage.day")
        defaults.set(requestsToday, forKey: "freeai.usage.count")
    }
}

// MARK: - Saved chats

struct FreeAISavedChat: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var updated: Date
    var messages: [FreeAIChatModel.Message]
}

nonisolated enum FreeAIChatStore {
    static let maxChats = 50

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("freeai-chats.json")
    }

    static func load() -> [FreeAISavedChat] {
        guard let data = try? Data(contentsOf: url),
              let chats = try? JSONDecoder().decode([FreeAISavedChat].self, from: data) else { return [] }
        return chats.sorted { $0.updated > $1.updated }
    }

    static func save(_ chats: [FreeAISavedChat]) {
        guard let data = try? JSONEncoder().encode(chats) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Chat model

@MainActor
final class FreeAIChatModel: ObservableObject {
    static let shared = FreeAIChatModel()

    private static let attachmentLimit = 60_000

    enum Role: String, Codable, Equatable { case user, model }

    struct Message: Identifiable, Equatable, Codable {
        var id = UUID()
        var role: Role
        var text: String
    }

    struct Attachment: Equatable {
        let name: String
        let text: String
        let truncated: Bool
    }

    // MARK: State

    @Published private(set) var messages: [Message] = []
    @Published private(set) var isBusy = false
    /// Bumped on every streamed chunk so the view can keep the bottom in sight.
    @Published private(set) var scrollTick = 0
    @Published var attachment: Attachment?
    /// Saved chats (newest first), kept on disk by FreeAIChatStore.
    @Published private(set) var chats: [FreeAISavedChat] = []
    @Published private(set) var currentChatID = UUID()
    @Published private(set) var errorMessage: String?
    @Published private(set) var errorHint: String?
    @Published private(set) var errorNeedsSettings = false
    @Published private(set) var errorIsQuota = false

    var canRetry: Bool { !isBusy && lastPrompt != nil }

    private var lastPrompt: String?
    private var task: Task<Void, Never>?
    private var epoch = 0                        // bumped by reset() so a stale task can't touch new state
    private var settings: FreeAISettings { .shared }

    init() {
        chats = FreeAIChatStore.load()
        if let last = chats.first {
            currentChatID = last.id
            messages = last.messages
            lastPrompt = last.messages.last(where: { $0.role == .user })?.text
        }
    }

    // MARK: Actions

    /// Returns false when nothing was sent (empty text, already busy, or no key) so the view keeps the draft.
    @discardableResult
    func send(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return false }
        guard settings.hasKey else { report(FreeAIError.missingKey); return false }

        clearError()
        lastPrompt = text
        messages.append(Message(role: .user, text: text))
        isBusy = true
        let epoch = self.epoch
        persist()
        task = Task { [weak self] in await self?.run(epoch: epoch) }
        return true
    }

    func stop() { task?.cancel() }

    /// Re-sends the last prompt after a failure.
    func retry() {
        guard canRetry, let prompt = lastPrompt else { return }
        if let i = messages.lastIndex(where: { $0.role == .user }) { messages.removeSubrange(i...) }
        send(prompt)
    }

    /// New chat: the current one stays in the history.
    func reset() {
        persist()
        startFresh()
    }

    private func startFresh() {
        currentChatID = UUID()
        epoch += 1
        task?.cancel()
        task = nil
        isBusy = false
        messages = []
        lastPrompt = nil
        clearError()
    }

    func attach(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let result = Self.extractText(from: url, limit: Self.attachmentLimit) else {
            setError("Couldn’t read text from “\(url.lastPathComponent)”.",
                     hint: "Plain text, source, subtitle files and PDFs with selectable text work.")
            return
        }
        clearError()
        attachment = Attachment(name: url.lastPathComponent, text: result.text, truncated: result.truncated)
    }

    func dismissError() { clearError() }

    // MARK: Local chat history

    /// Switches to a saved chat (the current one is saved first).
    func openChat(_ id: UUID) {
        guard id != currentChatID, let chat = chats.first(where: { $0.id == id }) else { return }
        persist()
        epoch += 1
        task?.cancel()
        task = nil
        isBusy = false
        currentChatID = chat.id
        messages = chat.messages
        lastPrompt = chat.messages.last(where: { $0.role == .user })?.text
        clearError()
        scrollTick &+= 1
    }

    func deleteChat(_ id: UUID) {
        chats.removeAll { $0.id == id }
        FreeAIChatStore.save(chats)
        if id == currentChatID { startFresh() }
    }

    func deleteAllChats() {
        chats = []
        FreeAIChatStore.save(chats)
        startFresh()
    }

    /// Upserts the current chat. Skips empty chats and unchanged ones (so just viewing doesn't reorder the list).
    private func persist() {
        let shown = messages.filter { !($0.role == .model && $0.text.isEmpty) }
        guard let first = shown.first(where: { $0.role == .user }) else { return }
        if let old = chats.first(where: { $0.id == currentChatID }), old.messages == shown { return }

        let line = first.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? first.text
        let chat = FreeAISavedChat(id: currentChatID, title: String(line.prefix(60)), updated: Date(), messages: shown)
        if let i = chats.firstIndex(where: { $0.id == chat.id }) { chats[i] = chat } else { chats.append(chat) }
        chats.sort { $0.updated > $1.updated }
        if chats.count > FreeAIChatStore.maxChats { chats.removeLast(chats.count - FreeAIChatStore.maxChats) }
        FreeAIChatStore.save(chats)
    }

    // MARK: Turn

    private func run(epoch: Int) async {
        defer { if epoch == self.epoch { isBusy = false; task = nil; persist() } }

        let outgoing = outgoingMessages()
        let bubble = Message(role: .model, text: "")
        messages.append(bubble)
        var text = ""

        do {
            FreeAIUsageTracker.shared.noteRequest()
            let stream = await FreeAIEngine.shared.chatStream(outgoing,
                                                              model: settings.model,
                                                              temperature: settings.temperature)
            for try await piece in stream {
                guard epoch == self.epoch else { return }
                text += piece
                setText(text, for: bubble.id)
            }
            guard epoch == self.epoch else { return }
            if text.isEmpty && !Task.isCancelled {
                removeMessage(bubble.id)
                setError("The model returned an empty reply.", hint: "Try again, or pick another model in Settings.")
            } else if text.isEmpty {
                removeMessage(bubble.id)
            }
        } catch {
            guard epoch == self.epoch else { return }
            if text.isEmpty { removeMessage(bubble.id) }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            report(error)
        }
    }

    /// System prompt (+ attached document) followed by the conversation so far.
    private func outgoingMessages() -> [FreeAIMessage] {
        var system = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.sendDocumentByDefault, let doc = attachment {
            system += "\n\nThe user attached a document named “\(doc.name)”" + (doc.truncated ? " (cut short)" : "")
                + ":\n<document>\n\(doc.text)\n</document>"
        }
        var out: [FreeAIMessage] = []
        if !system.isEmpty { out.append(.system(system)) }
        for m in messages where !m.text.isEmpty {
            out.append(m.role == .user ? .user(m.text) : .assistant(m.text))
        }
        return out
    }

    // MARK: Helpers

    private func setText(_ text: String, for id: UUID) {
        if let i = messages.lastIndex(where: { $0.id == id }) { messages[i].text = text }
        scrollTick &+= 1
    }

    private func removeMessage(_ id: UUID) {
        messages.removeAll { $0.id == id }
    }

    private func report(_ error: Error) {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost:
                setError("Can’t reach Free.ai.", hint: "Check your connection and try again.")
                return
            default: break
            }
        }
        guard let e = error as? FreeAIError else { setError(error.localizedDescription); return }
        switch e {
        case .missingKey:
            setError("Add your Free.ai API key.", hint: "Sign up at free.ai — 30,000 free tokens a day.", needsSettings: true)
        case .insufficientTokens:
            setError("Out of Free.ai tokens.",
                     hint: "Wait for the daily reset, use a self-hosted model, or buy tokens.", quota: true)
        case .rateLimited(let s):
            setError("Too many requests.", hint: s.map { "Try again in \(Int($0)) seconds." } ?? "Try again in a moment.", quota: true)
        case .http(let status, let message, let id):
            let hint = [message, id.map { "id: \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if status == 401 || status == 403 {
                setError("Free.ai rejected the API key.", hint: hint, needsSettings: true)
            } else {
                setError("Free.ai error \(status).", hint: hint, needsSettings: status == 400 || status == 404)
            }
        default:
            setError(e.errorDescription ?? "Something went wrong.")
        }
    }

    private func setError(_ message: String, hint: String? = nil, needsSettings: Bool = false, quota: Bool = false) {
        errorIsQuota = quota
        errorMessage = message
        errorHint = (hint?.isEmpty == false) ? hint : nil
        errorNeedsSettings = needsSettings
    }

    private func clearError() {
        errorMessage = nil
        errorHint = nil
        errorNeedsSettings = false
        errorIsQuota = false
    }

    // MARK: Attachment text

    private static func extractText(from url: URL, limit: Int) -> (text: String, truncated: Bool)? {
        var raw: String?
        if url.pathExtension.lowercased() == "pdf" {
            raw = PDFDocument(url: url)?.string
        } else if let data = try? Data(contentsOf: url) {
            raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1)
        }
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.count > limit ? (String(text.prefix(limit)), true) : (text, false)
    }
}