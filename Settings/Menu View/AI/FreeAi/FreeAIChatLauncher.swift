//
//  FreeAIChatLauncher.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  FreeAIChatView.swift
//  Free.ai engine — chat screen + the launcher the Menu tab pushes + chat history.
//
//  Same UI as GeminiChatView: presented full-screen so the keyboard and composer never fight the tab bar.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Launcher (Menu route)

/// Pushed by MenuView: immediately covers the screen with the chat and pops itself when the chat closes.
struct FreeAIChatLauncher: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @State private var presented = false
    @State private var didPresent = false

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .fullScreenCover(isPresented: $presented, onDismiss: { dismiss() }) {
                FreeAIChatView(onClose: { presented = false })
                    .tint(accentManager.current.accent)
                    .preferredColorScheme(.dark)
            }
            .onAppear {
                guard !didPresent else { return }
                didPresent = true
                // Let the push finish before presenting on top of it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { presented = true }
            }
    }
}

// MARK: - Chat

struct FreeAIChatView: View {
    var onClose: () -> Void

    @ObservedObject private var model = FreeAIChatModel.shared
    @ObservedObject private var settings = FreeAISettings.shared
    @ObservedObject private var usage = FreeAIUsageTracker.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens

    @State private var draft = ""
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showImporter = false
    @FocusState private var focused: Bool

    private var accent: Color { accentManager.current.accent }

    private var usageLabel: String { "\(usage.requestsToday) today" }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 10)

            conversation

            composer
        }
        .background(AppHeaderTheme.backgroundView())
        // Links in answers open in the in-app browser instead of Safari.
        .environment(\.openURL, OpenURLAction { url in handleLink(url) })
        .sheet(isPresented: $showHistory) {
            FreeAIHistoryView()
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .sheet(isPresented: $showSettings) {
            FreeAISettingsView()
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .pdf, .data]) { result in
            if case .success(let url) = result { model.attach(url) }
        }
        .onAppear {
            usage.refresh()
            if !settings.hasKey { showSettings = true }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI ASSISTANT")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                    startPoint: .leading, endPoint: .trailing))
                Text("Free.ai")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundColor(tokens.colors.textPrimary)
                HStack(spacing: 6) {
                    Text(settings.model)
                        .lineLimit(1)
                    Text("·")
                    Button { showSettings = true } label: {
                        Text(usageLabel)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 8)
            iconButton("clock.arrow.circlepath", label: "Chat history") { showHistory = true }
            iconButton("square.and.pencil", label: "New chat") {
                model.reset()
                draft = ""
            }
            iconButton("slider.horizontal.3", label: "Free.ai settings") { showSettings = true }
            iconButton("xmark", label: "Close") { focused = false; onClose() }
        }
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(tokens.colors.groupBackground))
                .overlay(Circle().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.messages.isEmpty && model.errorMessage == nil {
                        emptyState
                    }
                    ForEach(model.messages) { message in
                        row(message)
                    }
                    if showsTypingIndicator {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                        .padding(.leading, 2)
                    }
                    if let message = model.errorMessage {
                        errorCard(message)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.scrollTick) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: model.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.errorMessage) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var showsTypingIndicator: Bool {
        guard model.isBusy else { return false }
        guard let last = model.messages.last else { return true }
        return last.role != .model || last.text.isEmpty
    }

    @ViewBuilder
    private func row(_ message: FreeAIChatModel.Message) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(accent))
                    .textSelection(.enabled)
            }
        case .model:
            if !message.text.isEmpty {
                HStack {
                    markdown(message.text)
                        .font(.system(size: 15))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 16)
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = message.text
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Inline Markdown (bold, italics, code, links) with line breaks preserved. Bare http(s) URLs become tappable too.
    private func markdown(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var attributed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        let plain = String(attributed.characters)
        if let detector = Self.linkDetector {
            for match in detector.matches(in: plain, range: NSRange(location: 0, length: (plain as NSString).length)) {
                guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      let range = Range(match.range, in: plain),
                      let lower = AttributedString.Index(range.lowerBound, within: attributed),
                      let upper = AttributedString.Index(range.upperBound, within: attributed),
                      !attributed[lower..<upper].runs.contains(where: { $0.link != nil }) else { continue }
                attributed[lower..<upper].link = url
            }
        }
        return Text(attributed)
    }

    /// Tapped link: close the chat and hand the page to the in-app browser (new tab) through the app's own grim:// route.
    private func handleLink(_ url: URL) -> OpenURLAction.Result {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .systemAction }
        var comps = URLComponents()
        comps.scheme = "grim"
        comps.host = "open"
        comps.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        guard let target = comps.url else { return .systemAction }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        focused = false
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { UIApplication.shared.open(target) }
        return .handled
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(accentManager.current.tile)
                    .frame(width: 64, height: 64)
                Image(systemName: "sparkles")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(accentManager.current.soft)
            }
            Text("Ask anything, or attach a document.")
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textSecondary)

            VStack(spacing: 8) {
                if let doc = model.attachment {
                    suggestion("Summarize “\(doc.name)”", symbol: "text.alignleft") {
                        model.send("Summarize the attached document.")
                    }
                    suggestion("Translate it to \(settings.translateTarget)", symbol: "character.bubble") {
                        model.send("Translate the attached document to \(settings.translateTarget).")
                    }
                } else {
                    suggestion("Translate to \(settings.translateTarget)…", symbol: "character.bubble") {
                        draft = "Translate to \(settings.translateTarget): "
                        focused = true
                    }
                    suggestion("Summarize this text…", symbol: "text.alignleft") {
                        draft = "Summarize this text:\n\n"
                        focused = true
                    }
                }
                suggestion("Brainstorm ideas…", symbol: "lightbulb") {
                    draft = "Give me 10 ideas for "
                    focused = true
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private func suggestion(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accent)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: Error

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(tokens.colors.destructive)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                    if let hint = model.errorHint {
                        Text(hint)
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                Button { model.dismissError() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                if model.canRetry {
                    smallButton("Retry", symbol: "arrow.clockwise") { model.retry() }
                }
                if model.errorIsQuota && settings.model != FreeAIEngine.defaultChatModel {
                    smallButton("Use free model", symbol: "bolt.fill") {
                        settings.model = FreeAIEngine.defaultChatModel
                        model.retry()
                    }
                }
                if model.errorNeedsSettings {
                    smallButton("Settings", symbol: "slider.horizontal.3") { showSettings = true }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .fill(tokens.colors.destructive.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .strokeBorder(tokens.colors.destructive.opacity(0.35), lineWidth: 0.5))
    }

    private func smallButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(accent))
        }
        .buttonStyle(.plain)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 8) {
            if let doc = model.attachment {
                attachmentChip(doc)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    focused = false
                    showImporter = true
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Attach document")

                TextField("", text: $draft,
                          prompt: Text("Message Free.ai").foregroundColor(tokens.colors.textSecondary),
                          axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 15))
                    .foregroundColor(tokens.colors.textPrimary)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(tokens.colors.groupBackground))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(focused ? accent.opacity(0.75) : tokens.colors.divider,
                                      lineWidth: focused ? 1 : 0.5))

                sendButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color.black.opacity(0.35).ignoresSafeArea(edges: .bottom))
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendButton: some View {
        Button {
            if model.isBusy {
                model.stop()
            } else if model.send(draft) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                draft = ""
            }
        } label: {
            Image(systemName: model.isBusy ? "stop.fill" : "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 38, height: 38)
                .background(Circle().fill(model.isBusy || canSend ? accent : accent.opacity(0.3)))
        }
        .buttonStyle(.plain)
        .disabled(!model.isBusy && !canSend)
        .accessibilityLabel(model.isBusy ? "Stop" : "Send")
    }

    private func attachmentChip(_ doc: FreeAIChatModel.Attachment) -> some View {
        let sent = settings.sendDocumentByDefault
        return HStack(spacing: 8) {
            Image(systemName: "doc.text.fill")
                .font(.system(size: 12))
                .foregroundColor(accent)
            Text(doc.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1)
            if doc.truncated {
                Text("cut short")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 4)
            Button {
                settings.sendDocumentByDefault.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: sent ? "eye.fill" : "eye.slash.fill")
                    Text(sent ? "Sent" : "Not sent")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(sent ? accent : tokens.colors.textSecondary)
            }
            .buttonStyle(.plain)
            Button { model.attachment = nil } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove attachment")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tokens.colors.divider, lineWidth: 0.5))
    }
}

// MARK: - History

struct FreeAIHistoryView: View {
    @ObservedObject private var model = FreeAIChatModel.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDeleteAll = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI · FREE.AI")
                            .font(tokens.typography.eyebrow)
                            .tracking(tokens.typography.eyebrowTracking)
                            .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                            startPoint: .leading, endPoint: .trailing))
                        Text("Chat History")
                            .font(.system(size: 32, weight: .heavy, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                    }
                    Spacer(minLength: 8)
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(accent)
                }

                if model.chats.isEmpty {
                    Text("No saved chats yet.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    ForEach(model.chats) { chat in
                        row(chat)
                    }
                    Button(role: .destructive) { confirmDeleteAll = true } label: {
                        Text("Delete all chats")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.colors.destructive)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(AppHeaderTheme.backgroundView())
        .confirmationDialog("Delete all saved chats?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { model.deleteAllChats(); dismiss() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ chat: FreeAISavedChat) -> some View {
        let isCurrent = chat.id == model.currentChatID
        return HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                model.openChat(chat.id)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(chat.updated.formatted(.relative(presentation: .named)))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { model.deleteChat(chat.id) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete chat")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .strokeBorder(isCurrent ? accent.opacity(0.55) : tokens.colors.divider, lineWidth: isCurrent ? 0.9 : 0.5))
    }
}