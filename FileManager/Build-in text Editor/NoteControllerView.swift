//
//  NoteControllerView.swift
//  Grim
//
//  SwiftUI root: NoteControllerView, search bar, word-count bar, toast overlay, translation sheet.
//  Requires iOS 17+. Translation sheet requires iOS 17.4+.
//  Part of the note editor: NoteEditorModels.swift · NoteEditorUIKit.swift · NoteControllerView.swift · NoteEditorSyntax.swift
//

import SwiftUI
import UIKit
import Translation

// MARK: - NoteControllerView

public struct NoteControllerView: View {
    // Inject file info at call-site; ViewModel is initialised inside.
    let fileURL: URL?
    let onDismiss: (() -> Void)?
    /// Optional — when set, the editor auto-searches and jumps to the
    /// first match as soon as the file loads (used by content search).
    let initialSearchQuery: String?

    @StateObject private var viewModel = NoteEditorViewModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    public init(fileURL: URL? = nil, onDismiss: (() -> Void)? = nil, initialSearchQuery: String? = nil) {
        self.fileURL   = fileURL
        self.onDismiss = onDismiss
        self.initialSearchQuery = initialSearchQuery
    }

    public var body: some View {
        // NoteControllerView is designed to be pushed onto an existing
        // NavigationStack (e.g. OLEDLabView) OR presented as a sheet.
        // We do NOT embed our own NavigationStack here — nesting two
        // NavigationStacks causes the pushed destination to silently
        // never appear on iOS. All navigation modifiers (.navigationTitle,
        // .toolbar, etc.) attach directly to the ZStack; they propagate
        // correctly whether the view is pushed or wrapped in a sheet by
        // the caller.
        ZStack(alignment: .bottom) {
            editorStack
            ToastOverlay(manager: viewModel.toast)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(fileURL?.lastPathComponent ?? "Editor")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar { toolbarItems }
        .alert("Document Stats", isPresented: $viewModel.isShowingWordCountAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(viewModel.wordCountDetailText)
                .font(.system(size: 13, design: .monospaced))
        }
        .alert("Go to Line", isPresented: $viewModel.isShowingGoToLine) {
            TextField("Line number", text: $viewModel.goToLineText)
                .keyboardType(.numberPad)
            Button("Go")     { viewModel.confirmGoToLine() }
            Button("Cancel", role: .cancel) { viewModel.goToLineText = "" }
        }
        .confirmationDialog(
            "Unsaved Changes",
            isPresented: $viewModel.isShowingUnsavedAlert,
            titleVisibility: .visible
        ) {
            Button("Save & Close") {
                viewModel.save()
                onDismiss?()
                dismiss()
            }
            Button("Discard Changes", role: .destructive) {
                viewModel.discardDraft()
                onDismiss?()
                dismiss()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Do you want to save before closing?")
        }
        // Translation sheet (iOS 17.4+)
        .modifier(TranslationSheetModifier(
            isPresented: $viewModel.isShowingTranslation,
            text: viewModel.translateText
        ))
        .alert("Recover Unsaved Changes?", isPresented: $viewModel.isShowingRecoveryAlert) {
            Button("Restore") { viewModel.restoreDraft() }
            Button("Discard", role: .destructive) { viewModel.discardPendingDraft() }
        } message: {
            Text("A newer unsaved draft of this file was found from a previous session.")
        }
        // Autosave safety net: flush the draft as soon as we leave the foreground.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { viewModel.flushDraft() }
        }
        .onDisappear { viewModel.flushDraft() }
        .preferredColorScheme(.dark)
        .task {
            viewModel.fileURL = fileURL
            viewModel.initialSearchQuery = initialSearchQuery
            await viewModel.loadFile()
        }
    }

    // MARK: Sub-views

    private var editorStack: some View {
        VStack(spacing: 0) {
            if viewModel.isSearchVisible {
                searchBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            TextEditorRepresentable(viewModel: viewModel)

            WordCountBar(stats: viewModel.stats)
        }
    }

    // MARK: Search Bar

    private var matchCounterText: String {
        if viewModel.searchError { return "ERR" }
        if viewModel.searchMatches.isEmpty { return "–" }
        return "\(viewModel.currentMatchIndex + 1) / \(viewModel.searchMatches.count)"
    }

    private var matchCounterColor: Color {
        if viewModel.searchError { return EditorTheme.danger }
        return viewModel.searchMatches.isEmpty ? EditorTheme.textSecondary : EditorTheme.accent
    }

    private var searchBar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                // Row 1 — find field (with Aa / ab / .* chips) + navigation controls
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(EditorTheme.accentDim)
                        .frame(width: 16)

                    searchTextField(placeholder: "Find…", text: $viewModel.searchQuery,
                                    isError: viewModel.searchError, trailingInset: 76)
                        .overlay(alignment: .trailing) {
                            searchOptionChips.padding(.trailing, 4)
                        }
                        .onChange(of: viewModel.searchQuery) { _, _ in viewModel.performSearch() }

                    // Match counter pill
                    Text(matchCounterText)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(matchCounterColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(viewModel.searchMatches.isEmpty
                                      ? Color(white: 0.12)
                                      : EditorTheme.accent.opacity(0.14))
                        )
                        .frame(minWidth: 36)

                    searchIconButton("chevron.up",   enabled: !viewModel.searchMatches.isEmpty, action: viewModel.prevMatch)
                    searchIconButton("chevron.down", enabled: !viewModel.searchMatches.isEmpty, action: viewModel.nextMatch)

                    Divider()
                        .frame(height: 16)
                        .background(EditorTheme.border)

                    searchIconButton("xmark", enabled: true) {
                        withAnimation {
                            viewModel.isSearchVisible = false
                            viewModel.searchQuery = ""
                        }
                    }
                }

                // Row 2 — replace field + action buttons
                HStack(spacing: 6) {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(white: 0.35))
                        .frame(width: 16)

                    searchTextField(placeholder: viewModel.searchRegex ? "Replace…  ($1 = group)" : "Replace…",
                                    text: $viewModel.replaceQuery)

                    Button(action: viewModel.replaceCurrent) {
                        Text("1×")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .disabled(viewModel.searchMatches.isEmpty)
                    .foregroundColor(viewModel.searchMatches.isEmpty ? EditorTheme.textSecondary : EditorTheme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(viewModel.searchMatches.isEmpty
                                    ? EditorTheme.border
                                    : EditorTheme.accentDim, lineWidth: 0.75)
                    )

                    Button(action: viewModel.replaceAll) {
                        Text("All")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .disabled(viewModel.searchMatches.isEmpty)
                    .foregroundColor(viewModel.searchMatches.isEmpty ? EditorTheme.textSecondary : .black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(viewModel.searchMatches.isEmpty
                                  ? Color(white: 0.15)
                                  : EditorTheme.accent)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Bottom divider with fade
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [EditorTheme.border, EditorTheme.border.opacity(0)],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
                .frame(height: 0.5)
        }
        .background(EditorTheme.surfaceRaised)
    }

    /// Match Case · Whole Word · Regex — inside the find field, VS Code style.
    private var searchOptionChips: some View {
        HStack(spacing: 1) {
            optionChip("Aa", isOn: viewModel.searchCaseSensitive, label: "Match case") {
                viewModel.toggleSearchOption(.caseSensitive)
            }
            optionChip("ab", isOn: viewModel.searchWholeWord, underline: true, label: "Whole word") {
                viewModel.toggleSearchOption(.wholeWord)
            }
            optionChip(".*", isOn: viewModel.searchRegex, label: "Regular expression") {
                viewModel.toggleSearchOption(.regex)
            }
        }
    }

    private func optionChip(_ title: String, isOn: Bool, underline: Bool = false,
                            label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .underline(underline)
                .foregroundColor(isOn ? EditorTheme.accent : EditorTheme.textSecondary)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isOn ? EditorTheme.accent.opacity(0.18) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private func searchTextField(placeholder: String, text: Binding<String>,
                                 isError: Bool = false, trailingInset: CGFloat = 9) -> some View {
        let borderColor: Color = isError
            ? EditorTheme.danger
            : (text.wrappedValue.isEmpty ? EditorTheme.border : EditorTheme.accentDim)
        TextField("", text: text)
            .placeholder(when: text.wrappedValue.isEmpty) {
                Text(placeholder).foregroundColor(EditorTheme.textSecondary)
            }
            .padding(.leading, 9)
            .padding(.trailing, trailingInset)
            .padding(.vertical, 6)
            .background(Color(white: 0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(borderColor, lineWidth: 0.75)
            )
            .foregroundColor(EditorTheme.textPrimary)
            .font(.system(size: 13, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    @ViewBuilder
    private func searchIconButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .foregroundColor(enabled ? Color(white: 0.70) : Color(white: 0.28))
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button("Close") { handleClose() }
                .foregroundColor(Color(white: 0.65))
                .font(.system(size: 15))
        }

        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Button {
                viewModel.save()
            } label: {
                Text("Save")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(viewModel.hasUnsavedChanges ? EditorTheme.accent : EditorTheme.accentDim)
                    )
            }

            Menu {
                menuContent
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .foregroundColor(Color(white: 0.65))
            }
        }
    }

    // MARK: Menu

    @ViewBuilder
    private var menuContent: some View {

        // ── Edit history ──────────────────────────────────────────────────
        Button { viewModel.undo() } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
        }
        Button { viewModel.redo() } label: {
            Label("Redo", systemImage: "arrow.uturn.forward")
        }

        Divider()

        // ── Find / stats / navigation ─────────────────────────────────────
        Button {
            withAnimation { viewModel.isSearchVisible.toggle() }
        } label: {
            Label("Find & Replace", systemImage: "magnifyingglass")
        }

        Button { viewModel.showWordCountDetail() } label: {
            Label("Word Count", systemImage: "number")
        }

        Button { viewModel.isShowingGoToLine = true } label: {
            Label("Go to Line…", systemImage: "arrow.right.square")
        }

        Divider()

        // ── Selection / clipboard / translate ─────────────────────────────
        Button {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                viewModel.triggerSelectAll?()
            }
        } label: {
            Label("Select All", systemImage: "selection.pin.in.out")
        }

        Button { viewModel.copyAll() } label: {
            Label("Copy All", systemImage: "doc.on.doc")
        }

        Button {
            // Selection if any, else the whole document.
            viewModel.prepareTranslation(fallback: viewModel.selectedText())
        } label: {
            Label("Translate", systemImage: "translate")
        }

        if viewModel.canOpenInBrowser {
            Button { openInBrowser() } label: {
                Label("Open in Browser", systemImage: "safari")
            }
        }

        Divider()

        // ── Font size (nested menu keeps top-level tidy) ──────────────────
        Menu {
            Button { viewModel.increaseFontSize() } label: {
                Label("Larger  (\(Int(viewModel.fontSize) + (viewModel.fontSize < 24 ? 1 : 2))pt)", systemImage: "textformat.size.larger")
            }
            .disabled(viewModel.fontSize >= 72)

            Button { viewModel.decreaseFontSize() } label: {
                Label("Smaller  (\(Int(viewModel.fontSize) - (viewModel.fontSize <= 24 ? 1 : 2))pt)", systemImage: "textformat.size.smaller")
            }
            .disabled(viewModel.fontSize <= 9)
        } label: {
            Label("Font Size  \(Int(viewModel.fontSize))pt", systemImage: "textformat.size")
        }

        // ── Syntax ────────────────────────────────────────────────────────
        Menu {
            Button { viewModel.setLanguage(nil) } label: {
                if viewModel.languageOverride == nil {
                    Label("Auto-detect", systemImage: "checkmark")
                } else {
                    Text("Auto-detect")
                }
            }
            Divider()
            ForEach(SyntaxLanguage.allCases) { lang in
                Button { viewModel.setLanguage(lang) } label: {
                    if viewModel.languageOverride == lang {
                        Label(lang.title, systemImage: "checkmark")
                    } else {
                        Text(lang.title)
                    }
                }
            }
        } label: {
            Label("Syntax  \(viewModel.language.title)", systemImage: "chevron.left.forwardslash.chevron.right")
        }

        // ── Encoding ──────────────────────────────────────────────────────
        Menu {
            ForEach(EditorEncoding.allCases) { option in
                Button { viewModel.reopen(as: option) } label: {
                    if viewModel.encoding == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            Divider()
            Button { viewModel.saveAsUTF8() } label: {
                Label("Save as UTF-8", systemImage: "arrow.down.doc")
            }
            .disabled(viewModel.encoding == .utf8 || viewModel.isReadOnly)
        } label: {
            Label("Encoding  \(viewModel.encoding.title)", systemImage: "character.book.closed")
        }

        // ── Text tools (nested menu) ──────────────────────────────────────
        Menu {
            // Case
            Button { viewModel.toggleCase() } label: {
                Label("Toggle Case", systemImage: "textformat")
            }

            Divider()

            // Line operations
            Button { viewModel.moveLine(up: true) } label: {
                Label("Move Line Up", systemImage: "arrow.up.square")
            }
            Button { viewModel.moveLine(up: false) } label: {
                Label("Move Line Down", systemImage: "arrow.down.square")
            }
            Button { viewModel.toggleComment() } label: {
                Label("Toggle Comment", systemImage: "slash.circle")
            }
            Button { viewModel.duplicateLine() } label: {
                Label("Duplicate Line", systemImage: "plus.rectangle.on.rectangle")
            }
            Button { viewModel.indentLines() } label: {
                Label("Indent", systemImage: "increase.indent")
            }
            Button { viewModel.outdentLines() } label: {
                Label("Outdent", systemImage: "decrease.indent")
            }

            Divider()

            // Sort (selection-aware)
            Button { viewModel.sortLines(ascending: true) } label: {
                Label("Sort Lines A → Z", systemImage: "arrow.up.arrow.down")
            }
            Button { viewModel.sortLines(ascending: false) } label: {
                Label("Sort Lines Z → A", systemImage: "arrow.down.arrow.up")
            }

            Divider()

            // Cleanup (selection-aware)
            Button { viewModel.trimTrailingWhitespace() } label: {
                Label("Trim Trailing Whitespace", systemImage: "scissors")
            }
            Button { viewModel.removeBlankLines() } label: {
                Label("Remove Blank Lines", systemImage: "text.badge.minus")
            }
            Button { viewModel.removeDuplicateLines() } label: {
                Label("Remove Duplicate Lines", systemImage: "doc.on.doc.fill")
            }

            Divider()

            // Misc
            Button { viewModel.insertTimestamp() } label: {
                Label("Insert Timestamp", systemImage: "clock.badge.plus")
            }
            if #available(iOS 18.0, *) {
                Button { viewModel.toggleWritingTools() } label: {
                    Label(viewModel.writingTools ? "Writing Tools: On" : "Writing Tools: Off",
                          systemImage: "apple.intelligence")
                }
            }
            Button { viewModel.toggleSmartEditing() } label: {
                Label(viewModel.smartEditing ? "Smart Editing: On" : "Smart Editing: Off",
                      systemImage: "curlybraces")
            }
            Button { viewModel.toggleWordWrap() } label: {
                Label(
                    viewModel.wordWrap ? "Word Wrap: On" : "Word Wrap: Off",
                    systemImage: viewModel.wordWrap ? "text.alignleft" : "arrow.left.and.right.text.vertical"
                )
            }
            Button { viewModel.toggleLineNumbers() } label: {
                Label(viewModel.showLineNumbers ? "Line Numbers: On" : "Line Numbers: Off",
                      systemImage: "list.number")
            }
        } label: {
            Label("Text Tools", systemImage: "wand.and.stars")
        }

        Divider()

        // ── Destructive ───────────────────────────────────────────────────
        Button(role: .destructive) { viewModel.clearAll() } label: {
            Label("Clear All", systemImage: "trash")
        }
    }

    // MARK: Actions

    /// Saves if needed, closes the editor (a sheet would otherwise cover the browser),
    /// then MainAppView switches to the Browser tab and the browser opens the file.
    private func openInBrowser() {
        viewModel.prepareBrowserOpen { url in
            onDismiss?()
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                BrowserOpenRequests.shared.open(url)
            }
        }
    }

    private func handleClose() {
        if viewModel.hasUnsavedChanges {
            viewModel.isShowingUnsavedAlert = true
        } else {
            onDismiss?()
            dismiss()
        }
    }
}

// MARK: - Word Count Bar

/// Observes ONLY `EditorStatsModel`, so selection-drag ticks and word-count
/// updates re-render this 30pt bar and nothing else (not the toolbar, not the
/// editor representable).
private struct WordCountBar: View {
    @ObservedObject var stats: EditorStatsModel

    var body: some View {
        ZStack {
            EditorTheme.surfaceRaised
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(EditorTheme.border)
                        .frame(height: 0.5)
                }

            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    statItem(label: "W", value: stats.counts.words)
                    statDot()
                    statItem(label: "C", value: stats.counts.chars)
                    statDot()
                    statItem(label: "L", value: stats.counts.lines)
                }
                .padding(.leading, 14)

                Spacer()

                if let sel = stats.selection {
                    HStack(spacing: 4) {
                        Text("SEL")
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundColor(EditorTheme.accentDim)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(EditorTheme.accent.opacity(0.12))
                            )
                        Text("W \(sel.words)  C \(sel.chars)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(EditorTheme.accent)
                    }
                    .padding(.trailing, 14)
                }
            }
        }
        .frame(height: 30)
    }

    @ViewBuilder
    private func statItem(label: String, value: Int) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(EditorTheme.textSecondary.opacity(0.7))
            Text("\(value)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(EditorTheme.textSecondary)
        }
    }

    @ViewBuilder
    private func statDot() -> some View {
        Text("·")
            .font(.system(size: 12))
            .foregroundColor(Color(white: 0.22))
            .padding(.horizontal, 7)
    }
}

// MARK: - Toast Overlay

/// Observes the ToastManager directly, so a toast appearing/disappearing no
/// longer invalidates the entire NoteControllerView body.
private struct ToastOverlay: View {
    @ObservedObject var manager: ToastManager

    var body: some View {
        if let toast = manager.current {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(toast.type.color.opacity(0.18))
                        .frame(width: 28, height: 28)
                    Image(systemName: toast.type.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(toast.type.color)
                }

                Text(toast.text)
                    .foregroundColor(Color(white: 0.92))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(red: 0.1, green: 0.1, blue: 0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(toast.type.color.opacity(0.25), lineWidth: 0.75)
                    )
            )
            .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 6)
            .shadow(color: toast.type.color.opacity(0.12), radius: 10, x: 0, y: 0)
            .padding(.horizontal, 18)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Translation Sheet Modifier

/// Wraps the iOS 17.4+ `.translationPresentation` call inside a ViewModifier
/// so NoteControllerView stays clean and compiles on older SDKs too.
private struct TranslationSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
    }
}

// MARK: - View+Placeholder Helper

private extension View {
    /// Overlays a placeholder view when the condition is true.
    @ViewBuilder
    func placeholder<P: View>(
        when condition: Bool,
        alignment: Alignment = .leading,
        @ViewBuilder placeholder: () -> P
    ) -> some View {
        ZStack(alignment: alignment) {
            if condition { placeholder() }
            self
        }
    }
}
