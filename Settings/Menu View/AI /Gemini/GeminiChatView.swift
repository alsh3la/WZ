//
//  GeminiChatView.swift
//  Gemini engine — chat screen + the launcher the Menu tab pushes.
//
//  Presented full-screen (like RS Chat) so the keyboard and composer never fight the floating tab bar.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Launcher (Menu route)

/// Pushed by MenuView: immediately covers the screen with the chat and pops itself when the chat closes.
struct GeminiChatLauncher: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @State private var presented = false
    @State private var didPresent = false

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .fullScreenCover(isPresented: $presented, onDismiss: { dismiss() }) {
                GeminiChatView(onClose: { presented = false })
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

struct GeminiChatView: View {
    var onClose: () -> Void

    @ObservedObject private var model = GeminiChatModel.shared
    @ObservedObject private var settings = GeminiSettings.shared
    @ObservedObject private var usage = GeminiUsage.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens

    @State private var draft = ""
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showImporter = false
    /// "Save & Open": opens the saved file in the built-in text editor (LibraryTextEditorCover).
    @State private var editorTarget: LibraryEditorTarget?
    /// Amount typed into the "Convert ___ USD to BHD" shortcut.
    @State private var convertAmount = "100"
    @FocusState private var amountFocused: Bool
    /// "Save & Lyrics Editor": opens a saved .lrc in the Pro Editor.
    @State private var lyricsTarget: GeminiLyricsEditorTarget?
    @FocusState private var focused: Bool

    private var accent: Color { accentManager.current.accent }

    private var usageLabel: String {
        let used = usage.today.requests
        return usage.dailyRequestLimit > 0 ? "\(used)/\(usage.dailyRequestLimit) today" : "\(used) today"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 10)

            conversation

            composer
                .fullScreenCover(item: $lyricsTarget) { target in
                    GeminiLyricsEditor(url: target.url, onDone: { lyricsTarget = nil })
                        .ignoresSafeArea()
                        .preferredColorScheme(.dark)
                }
        }
        .background(AppHeaderTheme.backgroundView())
        .modifier(LibraryTextEditorCover(target: $editorTarget, onDismiss: {}))
        // Links in answers open in the in-app browser instead of Safari.
        .environment(\.openURL, OpenURLAction { url in handleLink(url) })
        .sheet(isPresented: $showHistory) {
            GeminiHistoryView()
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .sheet(isPresented: $showSettings) {
            GeminiSettingsView()
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .pdf, .data]) { result in
            if case .success(let url) = result { model.attach(url) }
        }
        .onAppear {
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
                Text("Gemini")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundColor(tokens.colors.textPrimary)
                HStack(spacing: 6) {
                    Text(settings.model)
                        .lineLimit(1)
                    Text("·")
                    Button { showSettings = true } label: {
                        Text(usageLabel)
                            .foregroundColor((usage.fraction ?? 0) >= 0.9 ? tokens.colors.destructive : tokens.colors.textSecondary)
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
            iconButton("slider.horizontal.3", label: "Gemini settings") { showSettings = true }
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
                    ForEach(model.pendingWrites) { plan in
                        pendingCard(plan)
                    }
                    if showsTypingIndicator {
                        // Live Intelligence: "Searching the web…", "Reading sources…", "Verifying…", "Generating…"
                        LiveStatusIndicator(stage: model.liveStage)
                    }
                    // Visible browsing: the research browser reading pages, on screen, with a Stop button.
                    ResearchPanelView(onStop: { model.stop() })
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
            .onChange(of: model.pendingWrites.count) { _, _ in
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
    private func row(_ message: GeminiChatModel.Message) -> some View {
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
                VStack(alignment: .leading, spacing: 8) {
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
                    // Live Intelligence: what was searched, the sources, verification, citations.
                    if let provenance = message.provenance {
                        let isLast = model.messages.last(where: { $0.role == .model })?.id == message.id
                        SourceCitationsView(provenance: provenance,
                                            canRefresh: isLast && model.canRefreshSources,
                                            onRefresh: { model.refreshLastAnswer() },
                                            onOpenInTabs: { openInBrowserTabs($0) })
                    }
                }
            }
        case .tool:
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(message.fileURL != nil ? message.text + " · Tap to open" : message.text)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .contentShape(Capsule())
            .onTapGesture { if let url = message.fileURL { openSaved(url) } }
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
    /// Reopens a file saved from the chat (.lrc in the Pro Editor, other text in the text editor).
    private func openSaved(_ saved: URL) {
        // The app container path can change between installs: rebuild it from the part after /Documents/.
        var url = saved
        if !FileManager.default.fileExists(atPath: url.path), let r = saved.path.range(of: "/Documents/") {
            url = LibraryStore.documents.appendingPathComponent(String(saved.path[r.upperBound...]))
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if url.pathExtension.lowercased() == "lrc" { lyricsTarget = GeminiLyricsEditorTarget(url: url) }
        else { editorTarget = LibraryEditorTarget(url: url) }
    }

    /// "Open sources in browser tabs": closes the chat and opens each source as a new tab, one after another.
    private func openInBrowserTabs(_ urls: [URL]) {
        let targets: [URL] = urls.compactMap { url in
            var comps = URLComponents()
            comps.scheme = "grim"
            comps.host = "open"
            comps.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
            return comps.url
        }
        guard !targets.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        focused = false
        onClose()
        for (i, target) in targets.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(i) * 0.6) { UIApplication.shared.open(target) }
        }
    }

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

    // MARK: Pending file (Save / Discard)

    private func pendingCard(_ plan: GeminiPendingWrite) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: plan.replaces ? "doc.badge.ellipsis" : "doc.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.displayPath)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .lineLimit(2)
                    Text("\(plan.summary) · \(plan.sizeText)")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                    if plan.replaces {
                        Text("Replaces the existing file")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.destructive)
                    }
                }
                Spacer(minLength: 0)
            }
            if !plan.preview.isEmpty {
                Text(plan.preview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(8)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.25)))
            }
            HStack(spacing: 8) {
                smallButton("Save", symbol: "square.and.arrow.down") {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    model.savePending(plan)
                }
                let isLRC = plan.url.pathExtension.lowercased() == "lrc"
                smallButton(isLRC ? "Save & Lyrics Editor" : "Save & Open",
                            symbol: isLRC ? "music.note.list" : "square.and.pencil") {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    if model.savePending(plan) {
                        if isLRC { lyricsTarget = GeminiLyricsEditorTarget(url: plan.url) }
                        else { editorTarget = LibraryEditorTarget(url: plan.url) }
                    }
                }
                Button { model.discardPending(plan) } label: {
                    Text("Discard")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(tokens.colors.groupBackground))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .strokeBorder(accent.opacity(0.45), lineWidth: 0.75))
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
                }
                convertShortcut
                if model.toolsEnabled {
                    suggestion("What’s in my Documents?", symbol: "folder") {
                        model.send("What’s in my Documents folder? Give me a short overview.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    /// "Convert [ 100 ] USD to BHD  ➤": edit the amount in place, tap the arrow (or Return) to convert.
    private var convertShortcut: some View {
        let cleaned = convertAmount.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        let valid = Double(cleaned) != nil
        return HStack(spacing: 8) {
            Image(systemName: "dollarsign.arrow.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(accent)
            Text("Convert")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.textPrimary)
            TextField("", text: $convertAmount, prompt: Text("0").foregroundColor(tokens.colors.textSecondary))
                .keyboardType(.decimalPad)
                .focused($amountFocused)
                .multilineTextAlignment(.center)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(accent)
                .frame(minWidth: 44, maxWidth: 90)
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            Text("USD to BHD")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.textPrimary)
            Button {
                guard valid else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                amountFocused = false
                model.send("\(cleaned) usd to bhd")
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(valid ? accent : accent.opacity(0.3))
            }
            .buttonStyle(.plain)
            .disabled(!valid)
            .accessibilityLabel("Convert")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Capsule().fill(tokens.colors.groupBackground))
        .overlay(Capsule().strokeBorder(amountFocused ? accent.opacity(0.75) : tokens.colors.divider,
                                        lineWidth: amountFocused ? 1 : 0.5))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if amountFocused {
                    Spacer()
                    Button("Convert") {
                        guard valid else { return }
                        amountFocused = false
                        model.send("\(cleaned) usd to bhd")
                    }
                }
            }
        }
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
                if model.errorIsQuota && settings.model.lowercased().contains("pro") {
                    smallButton("Switch to Flash", symbol: "bolt.fill") {
                        settings.model = "gemini-flash-latest"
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
            HStack {
                IntelligenceModeMenu()
                Spacer()
            }
            .padding(.leading, 4)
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
                          prompt: Text("Message Gemini").foregroundColor(tokens.colors.textSecondary),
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

    private func attachmentChip(_ doc: GeminiChatModel.Attachment) -> some View {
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
