//
//  GeminiChatModel.swift
//  Gemini engine — the conversation: history, streaming, tool-call loop, errors.
//
//  One shared instance, so the chat survives closing the screen and switching tabs.
//
//  Live Intelligence (AI/): before each turn, LiveIntelligenceEngine decides whether current
//  information is needed, retrieves and verifies sources, and AIContextBuilder adds them to THIS
//  request only (the saved history keeps the user's words). The answer's provenance — what was
//  actually searched, which sources, how verified — is stored on the message for the UI.
//

import Foundation
import SwiftUI

@MainActor
final class GeminiChatModel: ObservableObject {
    static let shared = GeminiChatModel()

    /// UserDefaults key for the "Let Gemini read my Documents" switch (default on).
    static let toolsKey = "gemini.toolsEnabled"
    private static let attachmentLimit = 60_000
    private static let maxToolRounds = 6

    enum Role: String, Codable, Equatable { case user, model, tool }

    struct Message: Identifiable, Equatable, Codable {
        var id = UUID()
        var role: Role
        var text: String
        /// Set on "Saved …" notes: the chip stays in the chat and reopens the file.
        var fileURL: URL? = nil
        /// Live Intelligence: what retrieval really happened for this answer (nil on older chats).
        var provenance: AIProvenance? = nil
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
    /// Saved chats (newest first), kept on disk by GeminiChatStore.
    @Published private(set) var chats: [GeminiSavedChat] = []
    @Published private(set) var currentChatID = UUID()
    /// Files Gemini wants to save. Nothing is written until the user taps Save on the card.
    @Published private(set) var pendingWrites: [GeminiPendingWrite] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var errorHint: String?
    @Published private(set) var errorNeedsSettings = false
    @Published private(set) var errorIsQuota = false
    /// Live Intelligence status line: searching / reading / verifying / generating.
    @Published private(set) var liveStage: IntelligenceStage?

    var canRetry: Bool { !isBusy && lastPrompt != nil }
    var toolsEnabled: Bool { UserDefaults.standard.object(forKey: Self.toolsKey) as? Bool ?? true }

    private var history: [GeminiContent] = []
    private var lastPrompt: String?
    private var task: Task<Void, Never>?
    private var epoch = 0                        // bumped by reset() so a stale task can't touch new state
    private let backend: GeminiBackend
    private var settings: GeminiSettings { .shared }

    // Live Intelligence state for the turn in flight.
    private let engine: LiveIntelligenceEngine
    private var turnContext: AIContext?
    private var turnBriefing: IntelligenceBriefing?
    private var turnProviderName = "Gemini"
    private var turnProviderNote: String?
    /// Where the current prompt sits in `history` (content index, part index).
    private var turnPrompt: (content: Int, part: Int, text: String)?
    /// History before the last turn, so "Refresh sources" can redo it without duplicating context.
    private var lastTurnSnapshot: [GeminiContent]?
    private var lastAnswerID: UUID?
    private var bypassCacheNextTurn = false

    init(backend: GeminiBackend? = nil, engine: LiveIntelligenceEngine = .shared) {
        self.backend = backend ?? GeminiClient(apiKey: { GeminiKeychain.load() })
        self.engine = engine
        // Pick up where the last session ended instead of starting empty.
        chats = GeminiChatStore.load()
        if let last = chats.first {
            currentChatID = last.id
            messages = last.messages
            history = last.history
            lastPrompt = last.messages.last(where: { $0.role == .user })?.text
        }
    }

    // MARK: Actions

    /// Returns false when nothing was sent (empty text, already busy, or no key) so the view keeps the draft.
    @discardableResult
    func send(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return false }
        // "100 usd to bhd" is answered locally from live rates: no Gemini request, no key needed.
        if let request = GeminiCurrency.parse(text) { answerCurrency(request, prompt: text); return true }
        guard settings.hasKey else { report(GeminiError.missingKey); return false }

        clearError()
        lastPrompt = text
        let snapshot = history                    // restored if this turn fails
        messages.append(Message(role: .user, text: text))

        // A stopped turn can leave a trailing user message; fold into it rather than send two in a row.
        if var last = history.last, last.role == "user", last.parts.allSatisfy({ $0.functionResponse == nil }) {
            last.parts.append(.text(text))
            history[history.count - 1] = last
            turnPrompt = (history.count - 1, last.parts.count - 1, text)
        } else {
            history.append(.user([.text(text)]))
            turnPrompt = (history.count - 1, 0, text)
        }

        lastTurnSnapshot = snapshot
        turnContext = nil
        turnBriefing = nil
        turnProviderNote = nil
        lastAnswerID = nil
        isBusy = true
        let epoch = self.epoch
        persist()
        task = Task { [weak self] in await self?.runTurn(prompt: text, snapshot: snapshot, epoch: epoch) }
        return true
    }

    /// Redoes the last answer with fresh sources (ignores the cache).
    func refreshLastAnswer() {
        guard !isBusy, let prompt = lastPrompt, let snapshot = lastTurnSnapshot,
              let i = messages.lastIndex(where: { $0.role == .user }) else { return }
        messages.removeSubrange(i...)
        history = snapshot
        bypassCacheNextTurn = true
        send(prompt)
    }

    /// True when the last answer used live sources and can be refreshed.
    var canRefreshSources: Bool {
        !isBusy && lastTurnSnapshot != nil && messages.last(where: { $0.role == .model })?.provenance?.usedLiveSources == true
    }

    func stop() { task?.cancel(); liveStage = nil }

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
        history = []
        pendingWrites = []
        lastPrompt = nil
        clearTurnState()
        lastTurnSnapshot = nil
        clearError()
    }

    func attach(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let result = GeminiAppTools.extractText(from: url, limit: Self.attachmentLimit) else {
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
        history = chat.history
        pendingWrites = []
        lastPrompt = chat.messages.last(where: { $0.role == .user })?.text
        clearTurnState()
        lastTurnSnapshot = nil
        clearError()
        scrollTick &+= 1
    }

    func deleteChat(_ id: UUID) {
        chats.removeAll { $0.id == id }
        GeminiChatStore.save(chats)
        if id == currentChatID { startFresh() }
    }

    func deleteAllChats() {
        chats = []
        GeminiChatStore.save(chats)
        startFresh()
    }

    /// Upserts the current chat. Skips empty chats and unchanged ones (so just viewing doesn't reorder the list).
    private func persist() {
        let shown = messages.filter { !($0.role == .model && $0.text.isEmpty) }
        guard let first = shown.first(where: { $0.role == .user }) else { return }
        if let old = chats.first(where: { $0.id == currentChatID }), old.messages == shown, old.history == history { return }

        let line = first.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? first.text
        let chat = GeminiSavedChat(id: currentChatID, title: String(line.prefix(60)), updated: Date(),
                                   messages: shown, history: history)
        if let i = chats.firstIndex(where: { $0.id == chat.id }) { chats[i] = chat } else { chats.append(chat) }
        chats.sort { $0.updated > $1.updated }
        if chats.count > GeminiChatStore.maxChats { chats.removeLast(chats.count - GeminiChatStore.maxChats) }
        GeminiChatStore.save(chats)
    }

    // MARK: Write-back (confirmation tap)

    @discardableResult
    func savePending(_ plan: GeminiPendingWrite) -> Bool {
        do {
            try GeminiAppTools.commit(plan)
            pendingWrites.removeAll { $0.id == plan.id }
            messages.append(Message(role: .tool, text: "Saved \(plan.displayPath)", fileURL: plan.url))
            scrollTick &+= 1
            persist()
            return true
        } catch {
            setError("Couldn’t save “\(plan.displayPath)”.", hint: error.localizedDescription)
            return false
        }
    }

    func discardPending(_ plan: GeminiPendingWrite) {
        pendingWrites.removeAll { $0.id == plan.id }
        messages.append(Message(role: .tool, text: "Discarded \(plan.displayPath)"))
        persist()
    }

    // MARK: Live Intelligence turn

    /// Retrieval first (when needed), then the reasoning provider.
    private func runTurn(prompt: String, snapshot: [GeminiContent], epoch: Int) async {
        let intel = IntelligenceSettings.shared
        let bypass = bypassCacheNextTurn
        bypassCacheNextTurn = false

        let briefing = await engine.prepare(question: prompt, mode: intel.mode, config: intel.config, bypassCache: bypass,
                                            onStage: { stage in
            Task { @MainActor [weak self] in
                guard let self, epoch == self.epoch, self.isBusy else { return }
                self.liveStage = stage
            }
        })
        guard epoch == self.epoch else { return }
        if Task.isCancelled {
            isBusy = false; task = nil; liveStage = nil; persist()
            return
        }

        let resolved = await AIProviderManager.shared.resolve()
        guard epoch == self.epoch else { return }
        let provider = resolved.provider
        turnProviderName = provider?.displayName ?? "Gemini"
        turnProviderNote = resolved.fallbackNote
        turnBriefing = briefing
        turnContext = AIContextBuilder.build(question: prompt, briefing: briefing, providerName: turnProviderName,
                                             evidenceBudget: provider?.evidenceBudgetChars ?? 24_000)
        liveStage = .generating

        if let provider, provider.id != .gemini {
            await runExternal(provider, snapshot: snapshot, epoch: epoch)
        } else {
            await run(snapshot: snapshot, epoch: epoch)
        }
    }

    /// Non-Gemini providers: text-only turn (Documents tools need Gemini function calling).
    private func runExternal(_ provider: AIProvider, snapshot: [GeminiContent], epoch: Int) async {
        defer { if epoch == self.epoch { isBusy = false; task = nil; liveStage = nil; persist() } }
        let bubble = Message(role: .model, text: "")
        messages.append(bubble)
        var text = ""
        do {
            let request = AIRequest(systemPrompt: systemPrompt(includeTools: false)
                                        + "\n\nYou are running on \(provider.displayName). The Documents tools are not available in this mode.",
                                    messages: Self.aiMessages(from: augmentedHistory()),
                                    temperature: settings.temperature)
            for try await chunk in provider.stream(request) {
                guard epoch == self.epoch else { return }
                if case .text(let t) = chunk {
                    text += t
                    setText(text, for: bubble.id)
                }
            }
            if Task.isCancelled { throw GeminiError.cancelled }
            guard !text.isEmpty else { throw AIProviderError.emptyResponse }
            history.append(.model([.text(text)]))
            lastAnswerID = bubble.id
            applyProvenance()
        } catch {
            guard epoch == self.epoch else { return }
            if text.isEmpty { removeMessage(bubble.id) } else if Task.isCancelled { history.append(.model([.text(text)])); return }
            if error is CancellationError { return }
            if let g = error as? GeminiError, g == .cancelled { return }
            if let a = error as? AIProviderError, a == .cancelled { return }
            history = snapshot
            report(error)
        }
    }

    /// Converts Gemini history to provider-neutral text messages (tool calls and results are skipped).
    private static func aiMessages(from contents: [GeminiContent]) -> [AIMessage] {
        contents.compactMap { c in
            let text = c.parts.compactMap { $0.thought == true ? nil : $0.text }.joined(separator: "\n")
            guard !text.isEmpty else { return nil }
            return AIMessage(role: c.role == "model" ? .assistant : .user, text: text)
        }
    }

    /// History for THIS request: the prompt part carries the retrieved evidence. `history` itself is untouched.
    private func augmentedHistory() -> [GeminiContent] {
        guard let ctx = turnContext, ctx.evidenceBlock != nil, let loc = turnPrompt,
              history.indices.contains(loc.content), history[loc.content].parts.indices.contains(loc.part),
              history[loc.content].parts[loc.part].text == loc.text else { return history }
        var copy = history
        copy[loc.content].parts[loc.part].text = AIContextBuilder.userTurn(question: loc.text, context: ctx)
        return copy
    }

    /// Stores provenance on the final answer and turns [S1] markers into links.
    private func applyProvenance() {
        defer { liveStage = nil }
        guard let briefing = turnBriefing, let id = lastAnswerID,
              let i = messages.lastIndex(where: { $0.id == id }) else { return }
        var provenance = briefing.provenance(providerName: turnProviderName)
        if let note = turnProviderNote { provenance.notes.insert(note, at: 0) }
        if !provenance.sources.isEmpty {
            let cited = CitationManager.process(messages[i].text, sources: provenance.sources)
            messages[i].text = cited.text
            provenance.sources = CitationManager.mark(provenance.sources, cited: cited.citedIDs)
            provenance.unknownCitations = cited.unknownIDs
        }
        messages[i].provenance = provenance
        scrollTick &+= 1
    }

    private func clearTurnState() {
        turnContext = nil
        turnBriefing = nil
        turnPrompt = nil
        turnProviderNote = nil
        lastAnswerID = nil
        bypassCacheNextTurn = false
        liveStage = nil
    }

    // MARK: Turn loop

    private func run(snapshot: [GeminiContent], epoch: Int) async {
        defer { if epoch == self.epoch { isBusy = false; task = nil; liveStage = nil; persist() } }
        do {
            for _ in 0..<Self.maxToolRounds {
                if try await round() == false { applyProvenance(); return }
            }
            messages.append(Message(role: .tool, text: "Stopped after \(Self.maxToolRounds) tool steps"))
        } catch {
            guard epoch == self.epoch else { return }
            if error is CancellationError { return }
            if let g = error as? GeminiError, g == .cancelled { return }
            history = snapshot
            if let g = error as? GeminiError, case .quotaExceeded = g { GeminiUsage.shared.noteLimitHit() }
            report(error)
        }
    }

    /// One request/response. Returns true when the model called tools and wants another round.
    private func round() async throws -> Bool {
        let epoch = self.epoch
        let bubble = Message(role: .model, text: "")
        messages.append(bubble)

        var text = ""
        var parts: [GeminiPart] = []
        var calls: [GeminiFunctionCall] = []
        var finish: String?
        var usage: GeminiResponse.Usage?

        GeminiUsage.shared.noteRequest()
        defer {
            if let usage {
                GeminiUsage.shared.noteTokens(prompt: usage.promptTokenCount,
                                              output: usage.candidatesTokenCount,
                                              thoughts: usage.thoughtsTokenCount)
            }
        }

        do {
            for try await event in backend.stream(model: settings.model, request: makeRequest()) {
                if let reason = event.blockReason { throw GeminiError.blocked(reason) }
                finish = event.finishReason ?? finish
                usage = event.usage ?? usage
                if !event.textDelta.isEmpty {
                    text += event.textDelta
                    setText(text, for: bubble.id)
                }
                parts.append(contentsOf: event.parts)
                calls.append(contentsOf: event.calls)
            }
            // Cancelling the consuming task ends the stream quietly instead of throwing.
            if Task.isCancelled { throw GeminiError.cancelled }
        } catch let error as GeminiError where error == .cancelled {
            if epoch == self.epoch {
                if text.isEmpty { removeMessage(bubble.id) } else { history.append(.model([.text(text)])) }
            }
            throw error
        } catch {
            if text.isEmpty { removeMessage(bubble.id) }
            throw error
        }

        if text.isEmpty { removeMessage(bubble.id) } else { lastAnswerID = bubble.id }
        if parts.isEmpty { throw GeminiError.emptyResponse(finish) }

        guard !calls.isEmpty else {
            history.append(.model(coalesced(parts)))
            return false
        }

        // Run the tools first, then record call + results together so history is never half-written.
        var responses: [GeminiPart] = []
        for call in calls {
            messages.append(Message(role: .tool, text: GeminiAppTools.label(for: call)))
            let result = await execute(call)
            responses.append(GeminiPart(functionResponse: GeminiFunctionResponse(name: call.name, response: result, id: call.id)))
        }
        scrollTick &+= 1
        history.append(.model(coalesced(parts)))
        history.append(.user(responses))
        return true
    }

    private func makeRequest() -> GeminiRequest {
        let thinking = settings.thinkingBudget.map { GeminiGenerationConfig.Thinking(thinkingBudget: $0, includeThoughts: nil) }
        return GeminiRequest(
            contents: augmentedHistory(),
            systemInstruction: GeminiContent(parts: [.text(systemPrompt(includeTools: toolsEnabled))]),
            tools: toolsEnabled ? [GeminiTool(functionDeclarations: GeminiAppTools.declarations)] : nil,
            toolConfig: nil,
            generationConfig: GeminiGenerationConfig(temperature: settings.temperature, topP: nil,
                                                     maxOutputTokens: nil, thinkingConfig: thinking))
    }

    /// Trusted instructions only. Retrieved web content never goes here (see augmentedHistory()).
    private func systemPrompt(includeTools: Bool) -> String {
        var system = "You are Gemini, the assistant built into RS Infinity, an iOS app with a browser, media library, music player, file manager and download manager. Reply in the language the user writes in. Be concise and direct; use Markdown sparingly."
        if includeTools {
            system += " You have tools to read the user's Documents folder. Use them when the user refers to their files; never guess file names or contents."
            system += " write_document and shift_timestamps only PREPARE a file: the user sees it and taps Save. Call them once with the final content, then tell the user to tap Save; never claim it is already saved. Use shift_timestamps (not read + rewrite) to fix subtitle or lyrics timing. Use convert_currency for exchange rates."
        }
        if GeminiRules.enabled {
            let rules = GeminiRules.load()
            if !rules.isEmpty {
                system += "\n\nThe user's own rules (follow them in every reply, unless they conflict with safety or with what the user asks right now):\n" + rules
            }
        }
        if settings.sendDocumentByDefault, let doc = attachment {
            system += "\n\nThe user attached a document named “\(doc.name)”" + (doc.truncated ? " (cut short)" : "")
                + ":\n<document>\n\(doc.text)\n</document>"
        }
        if let addendum = turnContext?.systemAddendum, !addendum.isEmpty {
            system += "\n\n# Live information\n" + addendum
        }
        return system
    }

    // MARK: Tool execution

    private func execute(_ call: GeminiFunctionCall) async -> [String: GeminiJSON] {
        if call.name == GeminiAppTools.currencyToolName { return await convertCurrency(call) }
        if GeminiAppTools.isWriteTool(call.name) { return stage(call) }
        return GeminiAppTools.run(call)
    }

    /// Plans the write and shows the Save card. The model is told it is waiting on the user.
    private func stage(_ call: GeminiFunctionCall) -> [String: GeminiJSON] {
        switch GeminiAppTools.planWrite(call) {
        case .failure(let failure):
            return ["error": .string(failure.message)]
        case .success(let plan):
            pendingWrites.removeAll { $0.url == plan.url }
            pendingWrites.append(plan)
            return ["status": .string("waiting_for_user"),
                    "message": .string("Prepared. The user now sees a Save button; nothing is written until they tap it. Do not call the tool again."),
                    "will_save_as": .string(plan.displayPath),
                    "summary": .string(plan.summary),
                    "replaces_existing_file": .bool(plan.replaces)]
        }
    }

    private func convertCurrency(_ call: GeminiFunctionCall) async -> [String: GeminiJSON] {
        let a = call.args ?? [:]
        guard let amount = a["amount"]?.string.flatMap({ Double($0) }), amount.isFinite,
              let from = a["from"]?.string?.uppercased(), let to = a["to"]?.string?.uppercased(),
              GeminiCurrency.isCode(from), GeminiCurrency.isCode(to) else {
            return ["error": .string("Need a numeric amount and two ISO currency codes.")]
        }
        do {
            let quote = try await GeminiCurrency.convert(GeminiCurrency.Request(amount: amount, from: from, to: to))
            var out: [String: GeminiJSON] = ["amount": .number(amount), "from": .string(from), "to": .string(to),
                                             "rate": .number(quote.rate), "result": .number(quote.result)]
            if let updated = quote.updated { out["rates_updated"] = .string(ISO8601DateFormatter().string(from: updated)) }
            return out
        } catch {
            return ["error": .string((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)]
        }
    }

    /// Instant local answer for "100 usd to bhd".
    private func answerCurrency(_ request: GeminiCurrency.Request, prompt: String) {
        clearError()
        lastPrompt = prompt
        messages.append(Message(role: .user, text: prompt))
        let bubble = Message(role: .model, text: "")
        messages.append(bubble)
        isBusy = true
        let epoch = self.epoch
        task = Task { [weak self] in
            var reply = ""
            var ok = false
            do {
                reply = try await GeminiCurrency.convert(request).formatted
                ok = true
            } catch {
                reply = Task.isCancelled ? "" : ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            guard let self, epoch == self.epoch else { return }
            if reply.isEmpty {
                self.removeMessage(bubble.id)
            } else {
                self.setText(reply, for: bubble.id)
                // Keep it in the context so follow-ups ("and in euro?") make sense.
                if ok, self.history.last?.role != "user" {
                    self.history.append(.user([.text(prompt)]))
                    self.history.append(.model([.text(reply)]))
                }
            }
            self.isBusy = false
            self.task = nil
            self.persist()
        }
    }

    // MARK: Helpers

    /// Streaming delivers many tiny text parts; join neighbours so history stays small.
    /// Function calls and signed parts are kept exactly as received (Gemini wants them echoed back).
    private func coalesced(_ parts: [GeminiPart]) -> [GeminiPart] {
        var out: [GeminiPart] = []
        for part in parts {
            if var last = out.last, let a = last.text, let b = part.text,
               last.functionCall == nil, part.functionCall == nil, part.thoughtSignature == nil {
                last.text = a + b
                out[out.count - 1] = last
            } else {
                out.append(part)
            }
        }
        return out
    }

    private func setText(_ text: String, for id: UUID) {
        if let i = messages.lastIndex(where: { $0.id == id }) { messages[i].text = text }
        scrollTick &+= 1
    }

    private func removeMessage(_ id: UUID) {
        messages.removeAll { $0.id == id }
    }

    private func report(_ error: Error) {
        if let g = error as? GeminiError {
            let needsSettings: Bool
            switch g {
            case .missingKey, .invalidKey, .badRequest: needsSettings = true
            default:                                    needsSettings = false
            }
            setError(g.errorDescription ?? "Something went wrong.", hint: g.hint, needsSettings: needsSettings)
            if case .quotaExceeded = g { errorIsQuota = true }
        } else {
            setError(error.localizedDescription)
        }
    }

    private func setError(_ message: String, hint: String? = nil, needsSettings: Bool = false) {
        errorIsQuota = false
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
}
