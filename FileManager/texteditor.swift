//
//  AppToastType.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  texteditor.swift
//
//
//  Created by rs on 12/05/2026.
//


// editorControllerView.swift
// Full SwiftUI port of TextEditorViewController.
//
// Architecture:
//   - NoteEditorViewModel  — @MainActor ObservableObject; owns all state + file I/O
//   - EditorContainerView  — UIView subclass; houses line-number gutter + UITextView
//   - TextEditorRepresentable — UIViewRepresentable bridge; Coordinator is UITextViewDelegate
//   - NoteControllerView   — root SwiftUI view; search bar, editor, word-count bar, toast overlay
//
// Requires iOS 16+. Translation sheet requires iOS 17.4+.

import Combine
import SwiftUI
import UIKit
import Translation

// MARK: - Toast System

enum AppToastType: Equatable {
    case success, error, warning, info

    var color: Color {
        switch self {
        case .success: return Color(red: 34/255,  green: 197/255, blue:  94/255)
        case .error:   return Color(red: 239/255, green:  68/255, blue:  68/255)
        case .warning: return Color(red: 251/255, green: 146/255, blue:  60/255)
        case .info:    return Color(red:  59/255, green: 130/255, blue: 246/255)
        }
    }

    var icon: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .error:   return "xmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .info:    return "info.circle.fill"
        }
    }
}

struct EditorToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let type: AppToastType
    let duration: TimeInterval
}

/// Queues toasts so they display one after another without overlapping.
@MainActor
final class ToastManager: ObservableObject {
    @Published var current: EditorToastMessage?

    private var queue: [EditorToastMessage] = []
    private var isShowing = false

    func show(_ text: String, type: AppToastType = .info, duration: TimeInterval = 3.0) {
        queue.append(EditorToastMessage(text: text, type: type, duration: duration))
        if !isShowing { processNext() }
    }

    private func processNext() {
        guard !queue.isEmpty else { isShowing = false; return }
        isShowing = true
        let item = queue.removeFirst()
        withAnimation(.interpolatingSpring(stiffness: 200, damping: 20)) {
            current = item
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + item.duration) { [weak self] in
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.25)) { self.current = nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.processNext()
            }
        }
    }
}

// MARK: - Editor Theme

enum EditorTheme {
    // UIColor variants (used inside UIViewRepresentable)
    static let background   = UIColor(red: 0.035, green: 0.035, blue: 0.04, alpha: 1)   // near-black with cool tint
    static let gutter       = UIColor(red: 0.035, green: 0.035, blue: 0.04, alpha: 1)
    static let text         = UIColor(white: 0.92, alpha: 1)
    static let tint         = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 1)
    static let searchMatch  = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 0.18)
    static let searchActive = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 0.7)
    static let keyword      = UIColor(red: 255/255, green: 107/255, blue: 179/255, alpha: 1) // rose-pink
    static let string       = UIColor(red: 255/255, green: 183/255, blue: 107/255, alpha: 1) // warm peach
    static let number       = UIColor(red: 140/255, green: 230/255, blue: 180/255, alpha: 1) // mint
    static let comment      = UIColor(red: 110/255, green: 160/255, blue: 130/255, alpha: 1) // muted sage

    // SwiftUI Color variants (used in SwiftUI layer)
    static let accent       = Color(red: 1, green: 178/255, blue: 20/255)               // amber
    static let accentDim    = Color(red: 1, green: 178/255, blue: 20/255).opacity(0.55) // dim amber
    static let surface      = Color(red: 0.035, green: 0.035, blue: 0.04)               // base surface
    static let surfaceRaised = Color(red: 0.085, green: 0.085, blue: 0.10)              // elevated card
    static let border       = Color(white: 0.18)                                        // subtle divider
    static let textPrimary  = Color(white: 0.88)
    static let textSecondary = Color(white: 0.42)
}

// MARK: - NoteEditorViewModel

@MainActor
final class NoteEditorViewModel: ObservableObject {

    // ── File ──────────────────────────────────────────────────────────────
    var fileURL: URL?
    /// Set by the caller (e.g. content search results) to auto-run a
    /// search and jump to the first match as soon as the file loads.
    var initialSearchQuery: String?
    private(set) var originalText: String = ""
    var hasUnsavedChanges: Bool { text != originalText }

    // ── Text ──────────────────────────────────────────────────────────────
    /// Canonical source of truth. NOT @Published — plain assignment on every
    /// keystroke is fine (cheap String copy); we just don't want @Published
    /// firing SwiftUI's render loop on every character.
    var text: String = ""

    /// True whenever the buffer differs from the saved file.
    /// @Published so the toolbar save-button can react without re-rendering
    /// the whole editor body.
    @Published var isDirty: Bool = false

    // ── Search ────────────────────────────────────────────────────────────
    @Published var searchQuery: String = ""
    @Published var replaceQuery: String = ""
    @Published var isSearchVisible: Bool = false
    @Published var searchMatches: [NSRange] = []
    @Published var currentMatchIndex: Int = 0

    // ── Word count ────────────────────────────────────────────────────────
    /// Raw values — NOT @Published individually to avoid 3× renders per update.
    var wordCount: Int = 0
    var charCount: Int = 0
    var lineCount: Int = 1
    /// Bumped once after debounce — fires one SwiftUI render instead of three.
    @Published var wordCountStamp: Int = 0

    @Published var selectionInfo: (words: Int, chars: Int)? = nil

    // ── Alerts / sheets ───────────────────────────────────────────────────
    @Published var isShowingWordCountAlert: Bool = false
    @Published var wordCountDetailText: String = ""
    @Published var isShowingGoToLine: Bool = false
    @Published var goToLineText: String = ""
    @Published var isShowingUnsavedAlert: Bool = false
    @Published var translateText: String = ""
    @Published var isShowingTranslation: Bool = false

    // ── Font size ─────────────────────────────────────────────────────────
    @Published var fontSize: CGFloat = 16

    // ── Word wrap ─────────────────────────────────────────────────────────
    @Published var wordWrap: Bool = false

    // ── Toast ─────────────────────────────────────────────────────────────
    let toast = ToastManager()
    private var toastCancellable: AnyCancellable?

    // ── UIKit callbacks (wired up in makeUIView) ──────────────────────────
    var scrollToRange: ((NSRange) -> Void)?
    var triggerSelectAll: (() -> Void)?
    var triggerGoToLine: ((Int) -> Void)?
    /// Called whenever search matches or syntax need re-rendering.
    var triggerApplyHighlights: (() -> Void)?
    /// Called to undo the last edit through UITextView's undoManager.
    var triggerUndo: (() -> Void)?
    /// Called to redo the last undone edit.
    var triggerRedo: (() -> Void)?
    /// Called when fontSize changes so UITextView + gutter refresh immediately.
    var triggerFontUpdate: (() -> Void)?
    /// Called to duplicate the current line.
    var triggerDuplicateLine: (() -> Void)?
    /// Called to cycle case of current selection or word.
    var triggerToggleCase: (() -> Void)?
    /// Called to insert a string at the current cursor position.
    var triggerInsertText: ((String) -> Void)?
    /// Called to indent selected lines by one tab stop.
    var triggerIndent: (() -> Void)?
    /// Called to outdent selected lines by one tab stop.
    var triggerOutdent: (() -> Void)?
    /// Called when wordWrap changes so UITextView updates its container.
    var triggerToggleWordWrap: (() -> Void)?

    // ── Cached syntax regexes ─────────────────────────────────────────────
    private(set) lazy var syntaxRegexes: [(regex: NSRegularExpression, color: UIColor)] = {
        let kw = ["func","var","let","if","else","class","return","import",
                  "struct","extension","true","false","nil","guard","init",
                  "override","super","self","enum","protocol","switch","case",
                  "for","while","break","continue","throw","throws","try","catch"]
        let kwPattern = "\\b(\(kw.joined(separator: "|")))\\b"
        return [
            (try! NSRegularExpression(pattern: kwPattern),                EditorTheme.keyword),
            (try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*""#),   EditorTheme.string),
            (try! NSRegularExpression(pattern: "//.*"),                   EditorTheme.comment),
            (try! NSRegularExpression(pattern: #"\b\d+\.?\d*\b"#),       EditorTheme.number),
        ]
    }()

    // MARK: Init

    init() {
        // Forward ToastManager changes only when the visible toast actually
        // changes — not on every internal timer tick.
        toastCancellable = toast.$current
            .map { $0?.id }
            .removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: File I/O

    func loadFile() async {
        guard let url = fileURL else {
            toast.show("No file to load", type: .warning)
            return
        }
        do {
            let content = try await Task.detached(priority: .userInitiated) {
                try String(contentsOf: url, encoding: .utf8)
            }.value
            text = content
            originalText = content
            updateWordCount()
            triggerApplyHighlights?()
            toast.show("File loaded", type: .success, duration: 2)

            if let query = initialSearchQuery, !query.isEmpty {
                searchQuery = query
                isSearchVisible = true
                performSearch()
            }
        } catch {
            text = "Error loading file: \(error.localizedDescription)"
            // Don't let Save overwrite the real file with this error message
            // (e.g. a binary / non-UTF-8 file opened by mistake).
            originalText = text
            fileURL = nil
            toast.show("Failed to load file", type: .error)
        }
    }

    func save() {
        guard let url = fileURL else { toast.show("No file selected", type: .warning); return }
        // Snapshot the current text so the async write captures a stable copy
        // even if the user keeps typing.
        let snapshot = text
        Task {
            do {
                // Perform the write off the main thread to avoid blocking the UI.
                try await Task.detached(priority: .userInitiated) {
                    try snapshot.write(to: url, atomically: true, encoding: .utf8)
                }.value
                self.originalText = snapshot
                self.toast.show("File saved", type: .success, duration: 2)
            } catch {
                self.toast.show("Failed to save: \(error.localizedDescription)", type: .error, duration: 3)
            }
        }
    }

    // MARK: Word Count

    func updateWordCount() {
        let words = text.isEmpty
            ? 0
            : text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
        wordCount = words
        charCount = text.count
        lineCount = text.isEmpty ? 1 : text.components(separatedBy: "\n").count
        wordCountStamp += 1
    }

    func updateSelectionInfo(from selectedText: String?) {
        guard let sel = selectedText, !sel.isEmpty else {
            if selectionInfo != nil { selectionInfo = nil }
            return
        }
        let words = sel.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
        let new = (words: words, chars: sel.count)
        if selectionInfo?.words != new.words || selectionInfo?.chars != new.chars {
            selectionInfo = new
        }
    }

    func showWordCountDetail() {
        let w  = text.isEmpty ? 0 : text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
        let c  = text.count
        let cn = text.filter { !$0.isWhitespace }.count
        let l  = text.isEmpty ? 1 : text.components(separatedBy: "\n").count
        let s  = text.components(separatedBy: CharacterSet(charactersIn: ".!?"))
                     .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        // Paragraphs: non-empty blocks separated by blank lines
        let paragraphs = text
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
        // Reading time at ~200 wpm
        let minutes = max(1, Int((Double(w) / 200.0).rounded(.up)))
        let readTime = minutes == 1 ? "~1 min" : "~\(minutes) min"
        wordCountDetailText =
            "Words:        \(w)\n" +
            "Characters:   \(c)\n" +
            "No spaces:    \(cn)\n" +
            "Lines:        \(l)\n" +
            "Sentences:    \(s)\n" +
            "Paragraphs:   \(paragraphs)\n" +
            "Reading time: \(readTime)"
        isShowingWordCountAlert = true
    }

    // MARK: Search & Replace

    func performSearch() {
        guard !searchQuery.isEmpty else {
            searchMatches = []
            currentMatchIndex = 0
            triggerApplyHighlights?()
            return
        }
        let ns = text as NSString
        var matches: [NSRange] = []
        var range = NSRange(location: 0, length: ns.length)
        while range.location < ns.length {
            range.length = ns.length - range.location
            let found = ns.range(of: searchQuery, options: .caseInsensitive, range: range)
            guard found.location != NSNotFound else { break }
            matches.append(found)
            range.location = found.location + found.length
        }
        searchMatches = matches
        if currentMatchIndex >= matches.count { currentMatchIndex = 0 }
        triggerApplyHighlights?()
        if !matches.isEmpty { scrollToRange?(matches[currentMatchIndex]) }
    }

    func nextMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % searchMatches.count
        triggerApplyHighlights?()
        scrollToRange?(searchMatches[currentMatchIndex])
    }

    func prevMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + searchMatches.count) % searchMatches.count
        triggerApplyHighlights?()
        scrollToRange?(searchMatches[currentMatchIndex])
    }

    func replaceCurrent() {
        guard !searchMatches.isEmpty,
              let swiftRange = Range(searchMatches[currentMatchIndex], in: text) else { return }
        text.replaceSubrange(swiftRange, with: replaceQuery)
        updateWordCount()
        performSearch()
        toast.show("Replaced 1 match", type: .success, duration: 2)
    }

    func replaceAll() {
        guard !searchQuery.isEmpty, !searchMatches.isEmpty else { return }
        let count = searchMatches.count
        text = (text as NSString).replacingOccurrences(
            of: searchQuery, with: replaceQuery,
            options: .caseInsensitive,
            range: NSRange(location: 0, length: (text as NSString).length)
        )
        updateWordCount()
        performSearch()
        toast.show("Replaced \(count) match\(count == 1 ? "" : "es")", type: .success, duration: 2)
    }

    // MARK: Go to Line

    func confirmGoToLine() {
        guard let n = Int(goToLineText), n > 0 else { return }
        goToLineText = ""
        isShowingGoToLine = false
        triggerGoToLine?(n)
    }

    // MARK: Clear All

    func clearAll() {
        text = ""
        updateWordCount()
        triggerApplyHighlights?()
    }

    // MARK: Translate

    func prepareTranslation(fallback selectedText: String?) {
        let textToTranslate = (selectedText?.isEmpty == false ? selectedText : nil) ?? text
        guard !textToTranslate.isEmpty else {
            toast.show("No text to translate", type: .warning, duration: 2)
            return
        }
        translateText = textToTranslate
        isShowingTranslation = true
    }

    // MARK: Copy All

    func copyAll() {
        guard !text.isEmpty else {
            toast.show("Nothing to copy", type: .warning, duration: 2)
            return
        }
        UIPasteboard.general.string = text
        toast.show("Copied to clipboard", type: .success, duration: 2)
    }

    // MARK: Font Size

    func increaseFontSize() {
        guard fontSize < 72 else { toast.show("Maximum font size reached", type: .info, duration: 2); return }
        fontSize += fontSize < 24 ? 1 : 2
        triggerFontUpdate?()
        toast.show("Font size: \(Int(fontSize))pt", type: .info, duration: 2)
    }

    func decreaseFontSize() {
        guard fontSize > 9 else { toast.show("Minimum font size reached", type: .info, duration: 2); return }
        fontSize -= fontSize <= 24 ? 1 : 2
        triggerFontUpdate?()
        toast.show("Font size: \(Int(fontSize))pt", type: .info, duration: 2)
    }

    // MARK: Undo / Redo (forwarded to UITextView)

    func undo() { triggerUndo?() }
    func redo() { triggerRedo?() }

    // MARK: Sort Lines

    func sortLines(ascending: Bool) {
        guard !text.isEmpty else { return }
        let lines = text.components(separatedBy: "\n")
        let sorted = ascending
            ? lines.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            : lines.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedDescending }
        text = sorted.joined(separator: "\n")
        updateWordCount()
        triggerApplyHighlights?()
        toast.show(ascending ? "Lines sorted A → Z" : "Lines sorted Z → A", type: .success, duration: 2)
    }

    // MARK: Trim Trailing Whitespace

    func trimTrailingWhitespace() {
        let trimmed = text
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
            .joined(separator: "\n")
        guard trimmed != text else {
            toast.show("No trailing whitespace found", type: .info, duration: 2)
            return
        }
        text = trimmed
        updateWordCount()
        triggerApplyHighlights?()
        toast.show("Trailing whitespace removed", type: .success, duration: 2)
    }

    // MARK: Remove Blank Lines

    func removeBlankLines() {
        let lines = text.components(separatedBy: "\n")
        let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard filtered.count != lines.count else {
            toast.show("No blank lines found", type: .info, duration: 2)
            return
        }
        let removed = lines.count - filtered.count
        text = filtered.joined(separator: "\n")
        updateWordCount()
        triggerApplyHighlights?()
        toast.show("Removed \(removed) blank line\(removed == 1 ? "" : "s")", type: .success, duration: 2)
    }

    // MARK: Remove Duplicate Lines

    func removeDuplicateLines() {
        let lines = text.components(separatedBy: "\n")
        var seen = Set<String>()
        let unique = lines.filter { seen.insert($0).inserted }
        let removed = lines.count - unique.count
        guard removed > 0 else {
            toast.show("No duplicate lines found", type: .info, duration: 2)
            return
        }
        text = unique.joined(separator: "\n")
        updateWordCount()
        triggerApplyHighlights?()
        toast.show("Removed \(removed) duplicate line\(removed == 1 ? "" : "s")", type: .success, duration: 2)
    }

    // MARK: Word Wrap Toggle

    func toggleWordWrap() {
        wordWrap.toggle()
        triggerToggleWordWrap?()
        toast.show(wordWrap ? "Word wrap on" : "Word wrap off", type: .info, duration: 2)
    }

    // MARK: Insert Timestamp

    func insertTimestamp() {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let stamp = formatter.string(from: Date())
        triggerInsertText?(stamp)
        toast.show("Timestamp inserted", type: .success, duration: 2)
    }

    // MARK: Duplicate Line / Toggle Case / Indent (forwarded to UITextView)

    func duplicateLine()  { triggerDuplicateLine?() }
    func toggleCase()     { triggerToggleCase?() }
    func indentLines()    { triggerIndent?() }
    func outdentLines()   { triggerOutdent?() }

}


// MARK: - SmartListProcessor

/// Intercepts Return key in UITextView to provide auto-incrementing
/// ordered lists and bullet continuation.
struct SmartListProcessor {

    // Ordered prefixes: 1., 1), 1-  (number + delimiter + REQUIRED space)
    private static let orderedPattern = #"^(\s*)(\d+)([-.)])(\s+)(.*)$"#
    // Unordered prefixes: - * • + ◦ ▸ → › – — ○ ● ✓ ✗  (bullet + REQUIRED space)
    private static let unorderedPattern = #"^(\s*)([-*•+◦▸→›–—○●✓✗])(\s+)(.*)$"#

    static func process(textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n" else { return true }

        let nsText = textView.text as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: range.location, length: 0))
        let line = nsText.substring(with: lineRange)
        // lineRange includes the trailing newline if present; strip it for matching
        let lineContent = line.hasSuffix("\n") ? String(line.dropLast()) : line

        // Check ordered list
        if let ordered = matchOrdered(lineContent), ordered.content.isEmpty {
            // Empty ordered item → remove prefix and exit list
            removePrefix(from: textView, lineRange: lineRange, pattern: orderedPattern, lineContent: lineContent)
            return false
        } else if let ordered = matchOrdered(lineContent) {
            let nextPrefix = "\(ordered.indent)\(ordered.number + 1)\(ordered.delimiter) "
            let insertion = "\n" + nextPrefix
            textView.textStorage.replaceCharacters(in: range, with: insertion)
            textView.selectedRange = NSRange(location: range.location + (insertion as NSString).length, length: 0)
            textView.delegate?.textViewDidChange?(textView)
            return false
        }

        // Check unordered list
        if let unordered = matchUnordered(lineContent), unordered.content.isEmpty {
            removePrefix(from: textView, lineRange: lineRange, pattern: unorderedPattern, lineContent: lineContent)
            return false
        } else if let unordered = matchUnordered(lineContent) {
            let nextPrefix = "\(unordered.indent)\(unordered.bullet) "
            let insertion = "\n" + nextPrefix
            textView.textStorage.replaceCharacters(in: range, with: insertion)
            textView.selectedRange = NSRange(location: range.location + (insertion as NSString).length, length: 0)
            textView.delegate?.textViewDidChange?(textView)
            return false
        }

        return true
    }

    // MARK: Helpers

    private static func removePrefix(from textView: UITextView, lineRange: NSRange, pattern: String, lineContent: String) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
        let matchRange = NSRange(location: 0, length: lineContent.utf16.count)
        guard let match = regex.firstMatch(in: lineContent, options: [], range: matchRange) else { return }

        // The full match covers indent + marker + spaces; remove it
        let deleteRange = NSRange(location: lineRange.location, length: match.range.length)
        textView.textStorage.replaceCharacters(in: deleteRange, with: "")
        textView.selectedRange = NSRange(location: deleteRange.location, length: 0)
        textView.delegate?.textViewDidChange?(textView)
    }

    private static func matchOrdered(_ line: String) -> (indent: String, number: Int, delimiter: String, content: String)? {
        guard let regex = try? NSRegularExpression(pattern: orderedPattern, options: []) else { return nil }
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, options: [], range: range) else { return nil }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        guard let number = Int((line as NSString).substring(with: match.range(at: 2))) else { return nil }
        let delimiter = (line as NSString).substring(with: match.range(at: 3))
        let content = (line as NSString).substring(with: match.range(at: 5))
        return (indent, number, delimiter, content)
    }

    private static func matchUnordered(_ line: String) -> (indent: String, bullet: String, content: String)? {
        guard let regex = try? NSRegularExpression(pattern: unorderedPattern, options: []) else { return nil }
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, options: [], range: range) else { return nil }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        let bullet = (line as NSString).substring(with: match.range(at: 2))
        let content = (line as NSString).substring(with: match.range(at: 4))
        return (indent, bullet, content)
    }
}
// MARK: - EditorContainerView

/// A UITextView whose auto-scroll-to-caret is opt-IN only.
///
/// UIKit normally calls `scrollRectToVisible` on its own, on basically any
/// layout pass, whenever this view is first responder — including layout
/// passes triggered by `allowsNonContiguousLayout` laying out newly
/// scrolled-into chunks of a large file, and by `applyHighlights()`
/// re-stamping attributes across the whole document. That correction can
/// land well after the triggering gesture has ended (layout catch-up and
/// the highlight pass are both async), so guarding on `isDragging` /
/// `isTracking` at the moment of the call is NOT reliable — the jump can
/// still land a beat later, after the user's finger is already off the
/// screen, and yank the content back toward wherever the caret sits.
///
/// Rather than guessing at timing, this view refuses every
/// `scrollRectToVisible` call by default and only performs one when
/// explicitly asked via `revealCaret()`. Call sites that genuinely want
/// caret-follow (typing, arrow-key cursor nudge, Go to Line, search-jump)
/// call `revealCaret()` themselves right when they need it; incidental
/// calls from UIKit's internal layout bookkeeping are silently dropped, no
/// matter when they land.
private final class StableTextView: UITextView {
    private var isProgrammaticScroll = false

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        guard isProgrammaticScroll else { return }
        super.scrollRectToVisible(rect, animated: false)
    }

    /// Explicitly scrolls to make `range` (defaults to the current
    /// selection, i.e. the caret) visible. This is the ONLY sanctioned way
    /// content should auto-scroll in response to the caret/selection.
    func revealCaret(_ range: NSRange? = nil) {
        isProgrammaticScroll = true
        scrollRangeToVisible(range ?? selectedRange)
        isProgrammaticScroll = false
    }
}

/// UIView subclass that holds the main UITextView.
final class EditorContainerView: UIView {
    let textView: UITextView = {
        let tv = StableTextView()
        tv.backgroundColor        = EditorTheme.background
        tv.textColor              = EditorTheme.text
        tv.tintColor               = EditorTheme.tint
        tv.font                   = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.autocorrectionType     = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType        = .no
        tv.smartDashesType        = .no
        tv.keyboardAppearance     = .dark
        tv.textContainerInset     = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
        // Non-contiguous layout lets TextKit lay out only the region near
        // the visible/edited area instead of the whole document up front.
        // With this off, a large file (tens of thousands of characters)
        // had to finish laying out end-to-end before the layout manager
        // could report an accurate caret rect — every completed chunk of
        // that layout pass re-triggered "scroll to keep the caret visible"
        // with a still-incomplete rect, producing several seconds of the
        // view creeping/jumping after a tap while layout caught up. This
        // is the standard TextKit fix for exactly that symptom on large
        // documents.
        tv.layoutManager.allowsNonContiguousLayout = true
        // No-wrap mode: wide container + horizontal scroll.
        tv.textContainer.widthTracksTextView  = false
        tv.textContainer.heightTracksTextView = false
        tv.textContainer.size                 = CGSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer.lineBreakMode        = .byClipping
        tv.isScrollEnabled                    = true
        tv.showsHorizontalScrollIndicator     = true
        return tv

    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    private func setupLayout() {
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

// MARK: - KeyboardAccessoryView

/// A horizontally-scrollable row of quick-insert keys shown above the software keyboard.
/// Buttons call back via `onInsert(text:moveCursorBack:)`:
/// - `text`           — the string to insert at the cursor
/// - `moveCursorBack` — when true, cursor lands *between* the pair (e.g. `(|)`)
final class KeyboardAccessoryView: UIInputView {

    var onInsert: ((_ text: String, _ moveCursorBack: Bool) -> Void)?

    /// Called when the user taps the dedicated dismiss-keyboard button.
    var onDismiss: (() -> Void)?

    // Keys: (label, insert, moveCursorBack)
    private let keys: [(String, String?, Bool)] = [
        ("Tab",  "    ", false),
        ("{  }", "{}", true),
        ("[  ]", "[]", true),
        ("(  )", "()", true),
        ("\"  \"", "\"\"", true),
        ("'  '", "''", true),
        ("<  >", "<>", true),
        (";",    ";",  false),
        (":",    ":",  false),
        ("->",   "->", false),
        ("=>",   "=>", false),
        ("//",   "// ", false),
        ("/**/", "/*  */", true),
        ("←",    nil,  false),   // cursor left  (special)
        ("→",    nil,  false),   // cursor right (special)
    ]

    // Arrow keys use nil insert — handled separately.
    private let scrollView  = UIScrollView()
    private let stackView   = UIStackView()

    // Callbacks for cursor nudging (no text insert).
    var onMoveCursor: ((_ offset: Int) -> Void)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44),
                   inputViewStyle: .keyboard)
        backgroundColor = UIColor(white: 0.12, alpha: 1)
        buildLayout()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator   = false
        scrollView.alwaysBounceHorizontal         = true
        addSubview(scrollView)

        // Fixed dismiss-keyboard button — lives outside the scroll view so
        // it's always reachable regardless of how far the quick-insert row
        // is scrolled, and is the one obvious way to hide the keyboard.
        let dismissButton = makeDismissButton()
        addSubview(dismissButton)

        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = UIColor(white: 0.35, alpha: 1)
        addSubview(divider)

        NSLayoutConstraint.activate([
            dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 34),
            dismissButton.heightAnchor.constraint(equalToConstant: 34),

            divider.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -8),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 26),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -4),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        stackView.axis         = .horizontal
        stackView.spacing      = 6
        stackView.alignment    = .center
        stackView.distribution = .equalSpacing
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])

        // Divider before arrow keys.
        let arrowLabels: Set<String> = ["←", "→"]

        for (index, (label, insert, moveCursorBack)) in keys.enumerated() {
            // Divider before arrow keys.
            if label == "←" {
                let divider = UIView()
                divider.backgroundColor = UIColor(white: 0.35, alpha: 1)
                divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
                divider.heightAnchor.constraint(equalToConstant: 26).isActive = true
                stackView.addArrangedSubview(divider)
            }

            let btn = makeKey(label: label,
                              insert: insert,
                              moveCursorBack: moveCursorBack,
                              isArrow: arrowLabels.contains(label))
            stackView.addArrangedSubview(btn)
        }
    }

    private func makeKey(label: String,
                         insert: String?,
                         moveCursorBack: Bool,
                         isArrow: Bool) -> UIButton {
        var config                        = UIButton.Configuration.filled()
        config.title                      = label
        config.baseForegroundColor        = .white
        config.baseBackgroundColor        = UIColor(white: 0.22, alpha: 1)
        config.contentInsets              = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        config.cornerStyle                = .fixed
        config.background.cornerRadius    = 6

        let btn = UIButton(configuration: config)
        btn.titleLabel?.font              = .monospacedSystemFont(ofSize: 14, weight: .regular)
        btn.layer.cornerRadius            = 6
        btn.translatesAutoresizingMaskIntoConstraints = false

        let action = UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isArrow {
                self?.onMoveCursor?(label == "←" ? -1 : 1)
            } else if let text = insert {
                self?.onInsert?(text, moveCursorBack)
            }
        }
        btn.addAction(action, for: .touchUpInside)
        return btn
    }

    private func makeDismissButton() -> UIButton {
        var config                     = UIButton.Configuration.filled()
        config.image                   = UIImage(systemName: "keyboard.chevron.compact.down")
        config.baseForegroundColor     = .white
        config.baseBackgroundColor     = UIColor(white: 0.22, alpha: 1)
        config.cornerStyle             = .fixed
        config.background.cornerRadius = 6

        let btn = UIButton(configuration: config)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.accessibilityLabel = "Hide keyboard"
        btn.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onDismiss?()
        }, for: .touchUpInside)
        return btn
    }
}

// MARK: - TextEditorRepresentable

struct TextEditorRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: NoteEditorViewModel

    // MARK: UIViewRepresentable

    func makeUIView(context: Context) -> EditorContainerView {
        let container = EditorContainerView()
        let coordinator = context.coordinator
        coordinator.container = container

        container.textView.delegate = coordinator

        // Wire ViewModel → UIKit callbacks
        // Use [weak container] throughout so that a SwiftUI rebuild which creates
        // a fresh EditorContainerView doesn't leave the old one strongly retained
        // by the viewModel's callback closures.
        viewModel.scrollToRange = { [weak container] range in
            (container?.textView as? StableTextView)?.revealCaret(range)
        }
        viewModel.triggerSelectAll = { [weak container] in
            container?.textView.becomeFirstResponder()
            container?.textView.selectAll(nil)
        }
        viewModel.triggerGoToLine = { [weak container] lineNumber in
            guard let tv = container?.textView else { return }
            let lines   = tv.text.components(separatedBy: "\n")
            let clamped = min(lineNumber, lines.count)
            var offset  = 0
            for i in 0..<(clamped - 1) { offset += lines[i].count + 1 }
            let range = NSRange(location: offset, length: 0)
            tv.selectedRange = range
            (tv as? StableTextView)?.revealCaret(range)
            tv.becomeFirstResponder()
        }
        viewModel.triggerApplyHighlights = { [weak coordinator] in
            coordinator?.applyHighlights()
        }
        viewModel.triggerUndo = { [weak container] in
            container?.textView.undoManager?.undo()
        }
        viewModel.triggerRedo = { [weak container] in
            container?.textView.undoManager?.redo()
        }
        viewModel.triggerFontUpdate = { [weak container, weak coordinator] in
            guard let container = container, let coordinator = coordinator else { return }
            let size = coordinator.viewModel.fontSize
            let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
            container.textView.font        = font
            coordinator.applyHighlights()
        }

        viewModel.triggerDuplicateLine = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText   = tv.text as NSString
            let cursor   = tv.selectedRange
            let lineRange = nsText.lineRange(for: NSRange(location: cursor.location, length: 0))
            let lineText  = nsText.substring(with: lineRange)
            let insertAt  = lineRange.location + lineRange.length
            let insertion = lineText.hasSuffix("\n") ? lineText : "\n" + lineText
            tv.textStorage.replaceCharacters(
                in: NSRange(location: insertAt, length: 0),
                with: insertion
            )
            tv.selectedRange = NSRange(location: insertAt + (insertion as NSString).length, length: 0)
            tv.delegate?.textViewDidChange?(tv)
        }

        viewModel.triggerToggleCase = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText = tv.text as NSString
            let effectiveRange: NSRange
            if tv.selectedRange.length > 0 {
                effectiveRange = tv.selectedRange
            } else {
                // Expand cursor to word boundaries using UTF-16 whitespace check.
                // ASCII whitespace code points: space=0x20, tab=0x09, LF=0x0A, CR=0x0D.
                func isSpace(_ c: unichar) -> Bool {
                    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D
                }
                var start = tv.selectedRange.location
                var end   = start
                while start > 0, !isSpace(nsText.character(at: start - 1)) { start -= 1 }
                while end < nsText.length, !isSpace(nsText.character(at: end))  { end   += 1 }
                effectiveRange = NSRange(location: start, length: end - start)
            }
            guard effectiveRange.length > 0 else { return }
            let original = nsText.substring(with: effectiveRange)
            let replacement: String
            if original == original.lowercased()  { replacement = original.uppercased()  }
            else if original == original.uppercased() { replacement = original.capitalized }
            else                                      { replacement = original.lowercased() }
            tv.textStorage.replaceCharacters(in: effectiveRange, with: replacement)
            tv.selectedRange = NSRange(location: effectiveRange.location,
                                       length: (replacement as NSString).length)
            tv.delegate?.textViewDidChange?(tv)
        }

        viewModel.triggerInsertText = { [weak container] string in
            guard let tv = container?.textView else { return }
            let range = tv.selectedRange
            tv.textStorage.replaceCharacters(in: range, with: string)
            tv.selectedRange = NSRange(location: range.location + (string as NSString).length, length: 0)
            tv.delegate?.textViewDidChange?(tv)
        }

        viewModel.triggerIndent = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText  = tv.text as NSString
            let block   = nsText.lineRange(for: tv.selectedRange)
            var lines   = nsText.substring(with: block).components(separatedBy: "\n")
            let trailing = lines.last == "" && lines.count > 1
            if trailing { lines.removeLast() }
            let result  = (trailing
                ? lines.map { "    " + $0 }.joined(separator: "\n") + "\n"
                : lines.map { "    " + $0 }.joined(separator: "\n"))
            tv.textStorage.replaceCharacters(in: block, with: result)
            tv.selectedRange = NSRange(location: block.location, length: (result as NSString).length)
            tv.delegate?.textViewDidChange?(tv)
        }

        viewModel.triggerOutdent = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText  = tv.text as NSString
            let block   = nsText.lineRange(for: tv.selectedRange)
            var lines   = nsText.substring(with: block).components(separatedBy: "\n")
            let trailing = lines.last == "" && lines.count > 1
            if trailing { lines.removeLast() }
            let outdented = lines.map { line -> String in
                if line.hasPrefix("    ") { return String(line.dropFirst(4)) }
                if line.hasPrefix("\t")   { return String(line.dropFirst(1)) }
                return line
            }
            let result = (trailing
                ? outdented.joined(separator: "\n") + "\n"
                : outdented.joined(separator: "\n"))
            tv.textStorage.replaceCharacters(in: block, with: result)
            tv.selectedRange = NSRange(location: block.location, length: (result as NSString).length)
            tv.delegate?.textViewDidChange?(tv)
        }

        viewModel.triggerToggleWordWrap = { [weak container] in
            guard let tv = container?.textView else { return }
            if tv.textContainer.widthTracksTextView {
                tv.textContainer.widthTracksTextView = false
                tv.textContainer.size = CGSize(width: 1_000_000,
                                               height: CGFloat.greatestFiniteMagnitude)
                tv.textContainer.lineBreakMode        = .byClipping
                tv.showsHorizontalScrollIndicator     = true
            } else {
                tv.textContainer.widthTracksTextView = true
                tv.textContainer.size = CGSize(width: tv.frame.width,
                                               height: CGFloat.greatestFiniteMagnitude)
                tv.textContainer.lineBreakMode        = .byWordWrapping
                tv.showsHorizontalScrollIndicator     = false
            }
            tv.layoutManager.ensureLayout(for: tv.textContainer)
        }

        // Keyboard Input Accessory View
        let accessory = KeyboardAccessoryView()
        accessory.onInsert = { [weak container] text, moveCursorBack in
            guard let tv = container?.textView else { return }
            let range = tv.selectedRange
            tv.textStorage.replaceCharacters(in: range, with: text)
            let insertedLen = (text as NSString).length
            // When moveCursorBack is true, place cursor between the pair.
            let cursorOffset = moveCursorBack ? insertedLen / 2 : insertedLen
            tv.selectedRange = NSRange(location: range.location + cursorOffset, length: 0)
            tv.delegate?.textViewDidChange?(tv)
        }
        accessory.onMoveCursor = { [weak container] offset in
            guard let tv = container?.textView else { return }
            let loc = tv.selectedRange.location
            let newLoc = max(0, min(tv.text.utf16.count, loc + offset))
            let newRange = NSRange(location: newLoc, length: 0)
            tv.selectedRange = newRange
            (tv as? StableTextView)?.revealCaret(newRange)
        }
        accessory.onDismiss = { [weak container] in
            container?.textView.resignFirstResponder()
        }
        container.textView.inputAccessoryView = accessory

        // Seed initial content
        container.textView.text = viewModel.text
        coordinator.applyHighlights()
        coordinator.registerKeyboardObservers()

        return container
    }

    func updateUIView(_ uiView: EditorContainerView, context: Context) {
        // While the user is actively typing, UIKit owns the buffer.
        // Never overwrite it from SwiftUI mid-edit — that was the blank-typing bug.
        guard !context.coordinator.isUserEditing else { return }

        // Sync text only when changed from outside UIKit (e.g. replaceAll, clearAll, load).
        // Programmatic UITextView.text assignment does NOT fire textViewDidChange, so no loop.
        guard uiView.textView.text != viewModel.text else { return }
        let savedCursor = uiView.textView.selectedRange
        let savedOffset = uiView.textView.contentOffset
        uiView.textView.text = viewModel.text
        // Restore cursor clamped to new length
        let maxLoc = (viewModel.text as NSString).length
        uiView.textView.selectedRange = NSRange(
            location: min(savedCursor.location, maxLoc), length: 0
        )
        uiView.textView.contentOffset = savedOffset
        context.coordinator.applyHighlights()
    }

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    // MARK: Coordinator

    final class Coordinator: NSObject, UITextViewDelegate {
        weak var container: EditorContainerView?
        let viewModel: NoteEditorViewModel
        private var highlightTimer: Timer?
        private var wordCountTimer: Timer?
        // Bumped on every applyHighlights() call; a background pass only
        // applies its result if this still matches, so a fast edit that
        // starts a newer pass can't have its textStorage overwritten by
        // an older, slower pass finishing late.
        private var highlightGeneration = 0
        private var keyboardObservers: [NSObjectProtocol] = []

        /// True while the user is actively editing — tells updateUIView to
        /// skip the text-overwrite so it never clobbers live keystrokes.
        var isUserEditing: Bool = false

        init(viewModel: NoteEditorViewModel) { self.viewModel = viewModel }

        deinit {
            highlightTimer?.invalidate()
            wordCountTimer?.invalidate()
            keyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        // MARK: UITextViewDelegate

        func textViewDidBeginEditing(_ textView: UITextView) {
            isUserEditing = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isUserEditing = false
            // Final sync when user leaves the field.
            viewModel.text = textView.text ?? ""
            viewModel.updateWordCount()
        }

        func textViewDidChange(_ textView: UITextView) {
            // Sync text every keystroke — it's a plain String assignment, not
            // a @Published write, so SwiftUI does NOT re-render here.
            viewModel.text = textView.text ?? ""
            viewModel.isDirty = true
            if viewModel.isSearchVisible && !viewModel.searchQuery.isEmpty {
                viewModel.performSearch()
            } else {
                scheduleHighlight()
            }
            scheduleWordCount()
            // Single choke point for every edit path (typing, bracket-insert,
            // indent/outdent, duplicate line all route through here) — follow
            // the caret explicitly rather than relying on StableTextView's
            // now-blocked automatic scroll.
            (textView as? StableTextView)?.revealCaret()
        }

        private func scheduleWordCount() {
            wordCountTimer?.invalidate()
            wordCountTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                self?.viewModel.updateWordCount()
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let range = textView.selectedTextRange else {
                Task { @MainActor in viewModel.updateSelectionInfo(from: nil) }
                return
            }
            let selText: String? = range.isEmpty ? nil : textView.text(in: range)
            Task { @MainActor in viewModel.updateSelectionInfo(from: selText) }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            return SmartListProcessor.process(textView: textView, shouldChangeTextIn: range, replacementText: text)
        }

        // MARK: Line Numbers

        // MARK: Syntax + Search Highlighting

        private func scheduleHighlight() {
            highlightTimer?.invalidate()
            highlightTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                self?.applyHighlights()
            }
        }

        func applyHighlights() {
            guard let tv = container?.textView, let text = tv.text else { return }
            let fullRange = NSRange(location: 0, length: text.utf16.count)

            // The 4 regex passes below run enumerateMatches over the WHOLE
            // document text. On a small file that's instant; on a large
            // one (tens of thousands of characters) it's real, blocking
            // main-thread work — every debounced edit and every file load
            // was running this synchronously on the main thread, which is
            // enough to visibly stall/stutter the UI on big files. Moving
            // just the matching (read-only, thread-safe over an immutable
            // String) to a background queue and hopping back to main only
            // to write the results into textStorage keeps the UI responsive
            // regardless of document size.
            let regexes           = viewModel.syntaxRegexes
            let searchMatches     = viewModel.searchMatches
            let currentMatchIndex = viewModel.currentMatchIndex
            let fontSize          = viewModel.fontSize
            highlightGeneration += 1
            let generation = highlightGeneration

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var syntaxRanges: [(NSRange, UIColor)] = []
                for (regex, color) in regexes {
                    regex.enumerateMatches(in: text, range: fullRange) { match, _, _ in
                        if let r = match?.range { syntaxRanges.append((r, color)) }
                    }
                }
                var searchRanges: [(NSRange, UIColor)] = []
                for (i, range) in searchMatches.enumerated() {
                    guard range.location + range.length <= fullRange.length else { continue }
                    let bg = (i == currentMatchIndex) ? EditorTheme.searchActive : EditorTheme.searchMatch
                    searchRanges.append((range, bg))
                }

                DispatchQueue.main.async {
                    guard let self = self,
                          generation == self.highlightGeneration,
                          let tv = self.container?.textView,
                          tv.text == text else { return }

                    // Mutate textStorage in place rather than reassigning
                    // tv.attributedText. Reassigning attributedText resets
                    // the UITextView's contentOffset and selection
                    // internally, and restoring them right after doesn't
                    // reliably work because layout hasn't caught up with
                    // the new text yet. An in-place textStorage edit only
                    // invalidates layout for the changed attribute ranges
                    // and never touches contentOffset or selection at all.
                    tv.textStorage.beginEditing()

                    // Base style — use the current dynamic font size, NOT a
                    // hardcoded constant, or every pass silently overwrites
                    // whatever font size the user set via the toolbar.
                    tv.textStorage.setAttributes([
                        .foregroundColor: EditorTheme.text,
                        .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
                    ], range: fullRange)

                    for (r, color) in syntaxRanges {
                        tv.textStorage.addAttribute(.foregroundColor, value: color, range: r)
                    }
                    for (r, bg) in searchRanges {
                        tv.textStorage.addAttribute(.backgroundColor, value: bg, range: r)
                    }

                    tv.textStorage.endEditing()
                }
            }
        }

        // MARK: Keyboard

        func registerKeyboardObservers() {
            let showObs = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillShowNotification,
                object: nil, queue: .main
            ) { [weak self] note in self?.handleKeyboardShow(note) }

            let hideObs = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillHideNotification,
                object: nil, queue: .main
            ) { [weak self] _ in self?.handleKeyboardHide() }

            keyboardObservers = [showObs, hideObs]
        }

        private func handleKeyboardShow(_ note: Notification) {
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let tv = container?.textView else { return }
            let safeBottom = tv.window?.safeAreaInsets.bottom ?? 0
            let kbHeight = max(frame.height - safeBottom, 0)
            let insets = UIEdgeInsets(top: 0, left: 0, bottom: kbHeight, right: 0)
            tv.contentInset                      = insets
            tv.verticalScrollIndicatorInsets     = insets
        }

        private func handleKeyboardHide() {
            guard let tv = container?.textView else { return }
            tv.contentInset                      = .zero
            tv.verticalScrollIndicatorInsets     = .zero
        }
    }
}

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
            toastOverlay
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

            wordCountBar
        }
    }

    // MARK: Search Bar

    private var searchBar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                // Row 1 — find field + navigation controls
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(EditorTheme.accentDim)
                        .frame(width: 16)

                    if #available(iOS 17.0, *) {
                        searchTextField(placeholder: "Find…", text: $viewModel.searchQuery)
                            .onChange(of: viewModel.searchQuery) { _, _ in viewModel.performSearch() }
                    }

                    // Match counter pill
                    Text(
                        viewModel.searchMatches.isEmpty
                        ? "–"
                        : "\(viewModel.currentMatchIndex + 1) / \(viewModel.searchMatches.count)"
                    )
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(viewModel.searchMatches.isEmpty ? EditorTheme.textSecondary : EditorTheme.accent)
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

                    searchTextField(placeholder: "Replace…", text: $viewModel.replaceQuery)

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

    @ViewBuilder
    private func searchTextField(placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text)
            .placeholder(when: text.wrappedValue.isEmpty) {
                Text(placeholder).foregroundColor(EditorTheme.textSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(white: 0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        text.wrappedValue.isEmpty ? EditorTheme.border : EditorTheme.accentDim,
                        lineWidth: 0.75
                    )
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

    // MARK: Word Count Bar

    private var wordCountBar: some View {
        ZStack {
            EditorTheme.surfaceRaised
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(EditorTheme.border)
                        .frame(height: 0.5)
                }

            HStack(spacing: 0) {
                // Read wordCountStamp so SwiftUI re-renders this bar when counts
                // update (wordCount/charCount/lineCount are not @Published).
                let _ = viewModel.wordCountStamp
                // Stat group: words · chars · lines
                HStack(spacing: 0) {
                    statItem(label: "W", value: viewModel.wordCount)
                    statDot()
                    statItem(label: "C", value: viewModel.charCount)
                    statDot()
                    statItem(label: "L", value: viewModel.lineCount)
                }
                .padding(.leading, 14)

                Spacer()

                // Selection info
                if let sel = viewModel.selectionInfo {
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
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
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

    // MARK: Toast Overlay

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = viewModel.toast.current {
            HStack(spacing: 10) {
                // Icon with colored background circle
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
        }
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
            // The Coordinator exposes the selected text via updateSelectionInfo;
            // here we pass the already-tracked selectionInfo words back as a
            // signal to use all text when nothing is selected.
            viewModel.prepareTranslation(fallback: nil)
        } label: {
            Label("Translate", systemImage: "translate")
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

        // ── Text tools (nested menu) ──────────────────────────────────────
        Menu {
            // Case
            Button { viewModel.toggleCase() } label: {
                Label("Toggle Case", systemImage: "textformat")
            }

            Divider()

            // Line operations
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

            // Sort
            Button { viewModel.sortLines(ascending: true) } label: {
                Label("Sort Lines A → Z", systemImage: "arrow.up.arrow.down")
            }
            Button { viewModel.sortLines(ascending: false) } label: {
                Label("Sort Lines Z → A", systemImage: "arrow.down.arrow.up")
            }

            Divider()

            // Cleanup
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
            Button { viewModel.toggleWordWrap() } label: {
                Label(
                    viewModel.wordWrap ? "Word Wrap: On" : "Word Wrap: Off",
                    systemImage: viewModel.wordWrap ? "text.alignleft" : "arrow.left.and.right.text.vertical"
                )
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

    private func handleClose() {
        if viewModel.hasUnsavedChanges {
            viewModel.isShowingUnsavedAlert = true
        } else {
            onDismiss?()
            dismiss()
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