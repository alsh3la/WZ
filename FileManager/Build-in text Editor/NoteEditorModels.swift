//
//  NoteEditorModels.swift
//  Grim
//
//  State & logic: toasts, text metrics, stats, theme, NoteEditorViewModel (file I/O, search, undoable edits, draft autosave).
//  Part of the note editor: NoteEditorModels.swift · NoteEditorUIKit.swift · NoteControllerView.swift · NoteEditorSyntax.swift
//

import Combine
import CryptoKit
import SwiftUI
import UIKit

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

// MARK: - Text Metrics

/// Pure, thread-safe statistics. Single pass over scalars/bytes — no
/// intermediate [String] allocations like `components(separatedBy:).filter`.
enum TextMetrics {
    nonisolated static func words(in text: String) -> Int {
        let whitespace = CharacterSet.whitespacesAndNewlines
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if whitespace.contains(scalar) {
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
        }
        return count
    }

    nonisolated static func lines(in text: String) -> Int {
        var n = 1
        for byte in text.utf8 where byte == 0x0A { n += 1 }
        return n
    }
}

// MARK: - Editor Stats

/// Counts + selection info live in their own object so that updating them
/// (every selection settle, every debounced word count) re-renders only the
/// word-count bar, never the whole editor screen.
@MainActor
final class EditorStatsModel: ObservableObject {
    struct Counts: Equatable { var words = 0; var chars = 0; var lines = 1 }
    struct Selection: Equatable { let words: Int; let chars: Int }

    @Published private(set) var counts = Counts()
    @Published private(set) var selection: Selection?

    func setCounts(_ new: Counts)       { if counts != new { counts = new } }
    func setSelection(_ new: Selection?) { if selection != new { selection = new } }
}

// MARK: - File Encoding

/// Encodings offered in the "Encoding" menu. Auto-detection on load is
/// BOM → UTF-8 → Windows-1252 → Latin-1; use the menu to reopen a file as
/// e.g. Windows-1256 (Arabic) or Windows-1254 (Turkish) when it looks wrong.
enum EditorEncoding: String, CaseIterable, Identifiable {
    case utf8, utf16LE, utf16BE, windows1252, windows1254, windows1256, latin1

    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8:        return "UTF-8"
        case .utf16LE:     return "UTF-16 LE"
        case .utf16BE:     return "UTF-16 BE"
        case .windows1252: return "Windows-1252 (Western)"
        case .windows1254: return "Windows-1254 (Turkish)"
        case .windows1256: return "Windows-1256 (Arabic)"
        case .latin1:      return "ISO Latin-1"
        }
    }

    nonisolated var encoding: String.Encoding {
        switch self {
        case .utf8:        return .utf8
        case .utf16LE:     return .utf16LittleEndian
        case .utf16BE:     return .utf16BigEndian
        case .windows1252: return .windowsCP1252
        case .windows1254: return .windowsCP1254
        case .windows1256:
            let cf = CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .latin1:      return .isoLatin1
        }
    }
}

// MARK: - Editor Theme

enum EditorTheme {
    // UIColor variants (used inside UIViewRepresentable)
    static let background   = UIColor(red: 0.035, green: 0.035, blue: 0.04, alpha: 1)   // near-black with cool tint
    static let gutter       = UIColor(red: 0.035, green: 0.035, blue: 0.04, alpha: 1)
    static let gutterBorder = UIColor(white: 0.12, alpha: 1)
    static let lineNumber       = UIColor(white: 0.30, alpha: 1)
    static let lineNumberActive = UIColor(red: 1, green: 178/255, blue: 20/255, alpha: 0.9)
    static let text         = UIColor(white: 0.92, alpha: 1)
    static let tint         = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 1)
    static let searchMatch  = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 0.18)
    static let searchActive = UIColor(red: 1,      green: 178/255, blue: 20/255, alpha: 0.7)
    static let keyword      = UIColor(red: 255/255, green: 107/255, blue: 179/255, alpha: 1) // rose-pink
    static let string       = UIColor(red: 255/255, green: 183/255, blue: 107/255, alpha: 1) // warm peach
    static let number       = UIColor(red: 140/255, green: 230/255, blue: 180/255, alpha: 1) // mint
    static let comment      = UIColor(red: 110/255, green: 160/255, blue: 130/255, alpha: 1) // muted sage
    static let typeName     = UIColor(red: 110/255, green: 200/255, blue: 255/255, alpha: 1) // sky
    static let function     = UIColor(red: 190/255, green: 165/255, blue: 255/255, alpha: 1) // lavender
    static let attribute    = UIColor(red:  95/255, green: 215/255, blue: 205/255, alpha: 1) // teal
    static let key          = UIColor(red: 130/255, green: 170/255, blue: 255/255, alpha: 1) // periwinkle
    static let heading      = UIColor(red: 1,       green: 178/255, blue: 20/255,  alpha: 1) // amber
    static let punctuation  = UIColor(white: 0.55, alpha: 1)

    // SwiftUI Color variants (used in SwiftUI layer)
    static let accent       = Color(red: 1, green: 178/255, blue: 20/255)               // amber
    static let accentDim    = Color(red: 1, green: 178/255, blue: 20/255).opacity(0.55) // dim amber
    static let surface      = Color(red: 0.035, green: 0.035, blue: 0.04)               // base surface
    static let surfaceRaised = Color(red: 0.085, green: 0.085, blue: 0.10)              // elevated card
    static let border       = Color(white: 0.18)                                        // subtle divider
    static let textPrimary  = Color(white: 0.88)
    static let textSecondary = Color(white: 0.42)
    static let danger       = Color(red: 239/255, green: 68/255, blue: 68/255)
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
    private var hasLoaded = false

    // ── Encoding / read-only ──────────────────────────────────────────────
    @Published private(set) var encoding: EditorEncoding = .utf8
    @Published private(set) var isReadOnly: Bool = false
    private var fileBOM = Data()
    private var encodingChanged = false
    var triggerSetEditable: ((Bool) -> Void)?

    // ── Syntax ────────────────────────────────────────────────────────────
    /// Effective language (override, else detected from file name / shebang).
    @Published private(set) var language: SyntaxLanguage = .plainText
    /// nil = auto-detect.
    @Published private(set) var languageOverride: SyntaxLanguage?
    /// Highlight rules for `language`; read by the coordinator.
    private(set) var syntaxRules: [SyntaxRule] = []

    // ── Apple Writing Tools (iOS 18+; the toggle is hidden on older systems) ──
    @Published var writingTools: Bool =
        (UserDefaults.standard.object(forKey: "editor.writingTools") as? Bool) ?? true
    var triggerSetWritingTools: ((Bool) -> Void)?
    func toggleWritingTools() {
        writingTools.toggle()
        UserDefaults.standard.set(writingTools, forKey: "editor.writingTools")
        triggerSetWritingTools?(writingTools)
        toast.show(writingTools ? "Writing Tools on" : "Writing Tools off", type: .info, duration: 2)
    }

    // ── Smart editing (auto-indent + bracket/quote pairing) ───────────────
    @Published var smartEditing: Bool =
        (UserDefaults.standard.object(forKey: "editor.smartEditing") as? Bool) ?? true
    func toggleSmartEditing() {
        smartEditing.toggle()
        UserDefaults.standard.set(smartEditing, forKey: "editor.smartEditing")
        toast.show(smartEditing ? "Smart editing on" : "Smart editing off", type: .info, duration: 2)
    }

    /// O(1) while clean; the full String compare only runs after an edit.
    var hasUnsavedChanges: Bool { isDirty && (encodingChanged || text != originalText) }

    // ── Text ──────────────────────────────────────────────────────────────
    /// Canonical source of truth. NOT @Published.
    /// Assigning it from anywhere EXCEPT the editor's own delegate (sort,
    /// trim, replace-all, load…) is an *external* edit and is pushed into the
    /// UITextView via `triggerSyncText`. Editor-originated changes go through
    /// `editorDidChange(_:)` and are never echoed back.
    var text: String = "" {
        didSet {
            guard !isApplyingEditorText else { return }
            if !isDirty { isDirty = true }
            triggerSyncText?()
            scheduleDraftSave()
        }
    }
    private var isApplyingEditorText = false

    func editorDidChange(_ newText: String) {
        isApplyingEditorText = true
        text = newText
        isApplyingEditorText = false
        if !isDirty { isDirty = true }   // avoid a redundant @Published send per keystroke
        scheduleDraftSave()
    }

    /// Applies a whole-document edit so that it is one undo step.
    func applyUndoableEdit(_ newText: String, actionName: String) {
        guard newText != text else { return }
        if let replace = triggerReplaceDocument {
            replace(newText, actionName)   // → delegate → editorDidChange
        } else {
            text = newText
        }
    }

    /// Replaces one range as one undo step (keeps scroll, small undo record).
    private func replaceRange(_ range: NSRange, with string: String, actionName: String, selectResult: Bool = false) {
        if let replace = triggerReplaceRange {
            replace(range, string, actionName, selectResult)   // → delegate → editorDidChange
        } else {
            let edited = NSMutableString(string: text)
            edited.replaceCharacters(in: range, with: string)
            text = edited as String
        }
    }

    /// True once the buffer has been edited since load/save.
    @Published var isDirty: Bool = false

    // ── Search ────────────────────────────────────────────────────────────
    @Published var searchQuery: String = ""
    @Published var replaceQuery: String = ""
    @Published var isSearchVisible: Bool = false
    @Published var searchMatches: [NSRange] = []
    @Published var currentMatchIndex: Int = 0
    /// True when regex mode is on and the pattern does not compile.
    @Published private(set) var searchError: Bool = false

    enum SearchOption { case caseSensitive, wholeWord, regex }

    @Published private(set) var searchCaseSensitive: Bool =
        (UserDefaults.standard.object(forKey: "editor.search.caseSensitive") as? Bool) ?? false
    @Published private(set) var searchWholeWord: Bool =
        (UserDefaults.standard.object(forKey: "editor.search.wholeWord") as? Bool) ?? false
    @Published private(set) var searchRegex: Bool =
        (UserDefaults.standard.object(forKey: "editor.search.regex") as? Bool) ?? false

    // ── Word count / selection (isolated observable) ──────────────────────
    let stats = EditorStatsModel()
    private var statsTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?

    // ── Alerts / sheets ───────────────────────────────────────────────────
    @Published var isShowingWordCountAlert: Bool = false
    @Published var wordCountDetailText: String = ""
    @Published var isShowingGoToLine: Bool = false
    @Published var goToLineText: String = ""
    @Published var isShowingUnsavedAlert: Bool = false
    @Published var translateText: String = ""
    @Published var isShowingTranslation: Bool = false

    // ── View settings (persisted) ─────────────────────────────────────────
    @Published var fontSize: CGFloat =
        CGFloat(min(72, max(9, (UserDefaults.standard.object(forKey: "editor.fontSize") as? Double) ?? 16)))
    @Published var wordWrap: Bool =
        (UserDefaults.standard.object(forKey: "editor.wordWrap") as? Bool) ?? false
    @Published var showLineNumbers: Bool =
        (UserDefaults.standard.object(forKey: "editor.lineNumbers") as? Bool) ?? true

    // ── Toast ─────────────────────────────────────────────────────────────
    let toast = ToastManager()

    // ── UIKit callbacks (wired up in makeUIView) ──────────────────────────
    /// Pushes `text` into the UITextView after an external edit.
    var triggerSyncText: (() -> Void)?
    /// Replaces the whole document THROUGH the undo manager (sort, trim,
    /// replace-all…). `triggerSyncText` is for load only and clears undo.
    var triggerReplaceDocument: ((_ newText: String, _ actionName: String) -> Void)?
    /// Replaces one range through the undo manager; optionally selects the result.
    var triggerReplaceRange: ((_ range: NSRange, _ text: String, _ actionName: String, _ selectResult: Bool) -> Void)?
    /// Current UITextView selection (UTF-16).
    var triggerGetSelection: (() -> NSRange)?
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
    /// Moves the selected line block up (true) or down (false).
    var triggerMoveLine: ((_ up: Bool) -> Void)?
    /// Toggles a language-aware comment on the selected lines.
    var triggerToggleComment: (() -> Void)?
    /// Applies word-wrap on/off to the text container.
    var triggerSetWordWrap: ((Bool) -> Void)?
    /// Shows/hides the line-number gutter.
    var triggerSetLineNumbers: ((Bool) -> Void)?

    // MARK: Syntax

    private func resolveLanguage(sample: String? = nil) {
        let lang = languageOverride ?? SyntaxLanguage.detect(fileURL: fileURL, text: sample ?? text)
        language = lang
        syntaxRules = SyntaxRules.rules(for: lang)
    }

    /// Menu: nil = auto-detect.
    func setLanguage(_ lang: SyntaxLanguage?) {
        languageOverride = lang
        resolveLanguage()
        triggerApplyHighlights?()
        toast.show("Syntax: \(language.title)\(lang == nil ? " (auto)" : "")", type: .info, duration: 2)
    }

    // MARK: File I/O

    func loadFile() async {
        // `.task` can re-fire if the view re-appears; never clobber edits.
        guard !hasLoaded else { return }
        guard let url = fileURL else {
            toast.show("No file to load", type: .warning)
            return
        }
        do {
            let d = try await Task.detached(priority: .userInitiated) {
                try NoteEditorViewModel.decode(Data(contentsOf: url), forcing: nil)
            }.value
            hasLoaded = true
            adopt(d)
            if !isReadOnly { await offerDraftRecovery(for: url, loaded: d.text) }
            else { draftChecked = true }
            updateWordCount()
            triggerApplyHighlights?()
            if isReadOnly {
                toast.show("Binary file — opened read-only", type: .warning, duration: 3)
            } else if encoding != .utf8 {
                toast.show("Opened as \(encoding.title)", type: .info, duration: 3)
            } else {
                toast.show("File loaded", type: .success, duration: 2)
            }

            if let query = initialSearchQuery, !query.isEmpty {
                searchQuery = query
                isSearchVisible = true
                performSearch()
            }
        } catch {
            text = "Error loading file: \(error.localizedDescription)"
            // Don't let Save overwrite the real file with this error message
            // (e.g. a binary / non-UTF-8 file opened by mistake).
            hasLoaded = true
            originalText = text
            isDirty = false
            fileURL = nil
            toast.show("Failed to load file", type: .error)
        }
    }

    // MARK: Encoding

    typealias Decoded = (text: String, encoding: String, bom: Data, binary: Bool)

    /// BOM → UTF-8 → Windows-1252 → Latin-1 (never fails). A NUL byte in the
    /// first 8 KB of a non-UTF-16 file means "binary": opened read-only so a
    /// save can't corrupt it. `forcing` is the user's explicit menu choice.
    nonisolated private static func decode(_ data: Data, forcing: String?) -> Decoded {
        let utf8BOM = Data([0xEF, 0xBB, 0xBF])
        let leBOM   = Data([0xFF, 0xFE])
        let beBOM   = Data([0xFE, 0xFF])

        var enc: EditorEncoding
        var bom = Data()
        var binary = false

        if let forcing, let forced = EditorEncoding(rawValue: forcing) {
            enc = forced
            switch forced {
            case .utf8:    if data.starts(with: utf8BOM) { bom = utf8BOM }
            case .utf16LE: if data.starts(with: leBOM)   { bom = leBOM }
            case .utf16BE: if data.starts(with: beBOM)   { bom = beBOM }
            default: break
            }
        } else if data.starts(with: utf8BOM) { enc = .utf8;    bom = utf8BOM
        } else if data.starts(with: leBOM)   { enc = .utf16LE; bom = leBOM
        } else if data.starts(with: beBOM)   { enc = .utf16BE; bom = beBOM
        } else {
            binary = data.prefix(8192).contains(0)
            if String(data: data, encoding: .utf8) != nil            { enc = .utf8 }
            else if String(data: data, encoding: .windowsCP1252) != nil { enc = .windows1252 }
            else                                                        { enc = .latin1 }
        }

        let body = data.dropFirst(bom.count)
        let text = String(data: body, encoding: enc.encoding)
            ?? String(data: body, encoding: .isoLatin1)
            ?? ""
        return (text, enc.rawValue, bom, binary)
    }

    private func adopt(_ d: Decoded) {
        encoding = EditorEncoding(rawValue: d.encoding) ?? .utf8
        fileBOM = d.bom
        encodingChanged = false
        isReadOnly = d.binary
        triggerSetEditable?(!d.binary)
        resolveLanguage(sample: d.text)   // before `text` so the first highlight pass is right
        text = d.text
        originalText = d.text
        isDirty = false
    }

    /// Menu: reinterpret the file's bytes with another encoding.
    func reopen(as newEncoding: EditorEncoding) {
        guard let url = fileURL else { return }
        guard !hasUnsavedChanges else {
            toast.show("Save or discard changes before changing encoding", type: .warning, duration: 3)
            return
        }
        Task { [weak self] in
            do {
                let d = try await Task.detached(priority: .userInitiated) {
                    try NoteEditorViewModel.decode(Data(contentsOf: url), forcing: newEncoding.rawValue)
                }.value
                guard let self else { return }
                self.adopt(d)
                self.updateWordCount()
                self.triggerApplyHighlights?()
                self.toast.show("Reopened as \(newEncoding.title)", type: .info, duration: 2)
            } catch {
                self?.toast.show("Failed to reopen: \(error.localizedDescription)", type: .error, duration: 3)
            }
        }
    }

    /// Menu: keep the text, write it as UTF-8 on next save.
    func saveAsUTF8() {
        guard encoding != .utf8, !isReadOnly else { return }
        encoding = .utf8
        fileBOM = Data()
        encodingChanged = true
        if !isDirty { isDirty = true }
        toast.show("Will save as UTF-8", type: .info, duration: 2)
    }

    // MARK: Open in Browser

    private static let browserExtensions: Set<String> = ["html", "htm", "xhtml", "svg"]

    /// Shows "Open in Browser" in the menu.
    var canOpenInBrowser: Bool {
        guard let ext = fileURL?.pathExtension.lowercased() else { return false }
        return Self.browserExtensions.contains(ext)
    }

    /// Saves first when there are unsaved edits (the browser reads the file on disk), then hands the URL over.
    func prepareBrowserOpen(_ go: @escaping (URL) -> Void) {
        guard let url = fileURL else { toast.show("No file selected", type: .warning); return }
        if hasUnsavedChanges, !isReadOnly {
            save { go(url) }
        } else {
            go(url)
        }
    }

    /// `completion` runs only after a successful write.
    func save(then completion: (() -> Void)? = nil) {
        guard !isReadOnly else { toast.show("This file is read-only", type: .warning); return }
        guard let url = fileURL else { toast.show("No file selected", type: .warning); return }
        // Snapshot so the async write captures a stable copy even if the user keeps typing.
        let snapshot = text
        let enc = encoding.encoding
        let bom = fileBOM
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    // Strict (non-lossy): refuse rather than silently mangle characters.
                    guard let body = snapshot.data(using: enc, allowLossyConversion: false) else {
                        throw CocoaError(.fileWriteInapplicableStringEncoding)
                    }
                    var data = bom
                    data.append(body)
                    try data.write(to: url, options: .atomic)
                }.value
                self.originalText = snapshot
                self.encodingChanged = false
                if self.text == snapshot {
                    self.isDirty = false
                    self.draftSaveTask?.cancel()
                    self.removeDraft()
                }
                self.toast.show("File saved", type: .success, duration: 2)
                completion?()
            } catch let error as CocoaError where error.code == .fileWriteInapplicableStringEncoding {
                self.toast.show("Can't represent this text in \(self.encoding.title) — use Encoding ▸ Save as UTF-8",
                                type: .error, duration: 4)
            } catch {
                self.toast.show("Failed to save: \(error.localizedDescription)", type: .error, duration: 3)
            }
        }
    }

    // MARK: Draft Autosave / Recovery

    /// Shown on open when a newer unsaved draft of this file exists.
    @Published var isShowingRecoveryAlert: Bool = false
    private var pendingDraft: String?
    private var draftChecked = false
    private var draftSaveTask: Task<Void, Never>?
    private var draftChain: Task<Void, Never>?

    /// One draft file per source file, keyed by a hash of its path.
    private var draftURL: URL? {
        guard let path = fileURL?.path else { return nil }
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("EditorDrafts", isDirectory: true)
                   .appendingPathComponent("\(key).draft")
    }

    /// Debounced: writes the draft ~2s after the last edit.
    private func scheduleDraftSave() {
        guard fileURL != nil else { return }
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.writeDraftNow()
        }
    }

    /// Call when the app backgrounds or the editor disappears.
    func flushDraft() {
        draftSaveTask?.cancel()
        writeDraftNow()
    }

    private func writeDraftNow() {
        // Never touch the draft file before the recovery question is settled.
        guard draftChecked, pendingDraft == nil, let url = draftURL else { return }
        guard isDirty, text != originalText else { removeDraft(); return }
        let snapshot = text
        enqueueDraftOp {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? snapshot.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func removeDraft() {
        guard let url = draftURL else { return }
        enqueueDraftOp { try? FileManager.default.removeItem(at: url) }
    }

    /// Draft writes/removals run off-main but strictly in order, so an old
    /// write can never land after a newer remove.
    private func enqueueDraftOp(_ op: @escaping @Sendable () -> Void) {
        let previous = draftChain
        draftChain = Task.detached(priority: .utility) {
            await previous?.value
            op()
        }
    }

    private func offerDraftRecovery(for url: URL, loaded: String) async {
        defer { draftChecked = true }
        guard let draftURL else { return }
        let draft = await Task.detached(priority: .utility) {
            NoteEditorViewModel.readDraft(at: draftURL, fileURL: url, differingFrom: loaded)
        }.value
        guard let draft else { return }
        pendingDraft = draft
        isShowingRecoveryAlert = true
    }

    nonisolated private static func readDraft(at draftURL: URL, fileURL: URL, differingFrom loaded: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: draftURL.path),
              let draft = try? String(contentsOf: draftURL, encoding: .utf8) else { return nil }
        let draftDate = (try? draftURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let fileDate  = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        // File changed after the draft was written, or nothing to recover → stale.
        if let d = draftDate, let f = fileDate, d <= f { try? fm.removeItem(at: draftURL); return nil }
        if draft == loaded { try? fm.removeItem(at: draftURL); return nil }
        return draft
    }

    func restoreDraft() {
        guard let draft = pendingDraft else { return }
        pendingDraft = nil
        applyUndoableEdit(draft, actionName: "Restore Draft")
        scheduleDraftSave()
    }

    func discardPendingDraft() {
        pendingDraft = nil
        removeDraft()
    }

    /// User chose "Discard Changes" on close.
    func discardDraft() {
        draftSaveTask?.cancel()
        pendingDraft = nil
        isDirty = false
        removeDraft()
    }

    // MARK: Word Count

    /// Computed off the main thread; only the stats bar re-renders.
    func updateWordCount() {
        let snapshot = text
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            let r = await Task.detached(priority: .utility) {
                (TextMetrics.words(in: snapshot), snapshot.count, TextMetrics.lines(in: snapshot))
            }.value
            guard !Task.isCancelled, let self else { return }
            self.stats.setCounts(.init(words: r.0, chars: r.1, lines: r.2))
        }
    }

    func showWordCountDetail() {
        let w  = TextMetrics.words(in: text)
        let c  = text.count
        let cn = text.filter { !$0.isWhitespace }.count
        let l  = TextMetrics.lines(in: text)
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

    func toggleSearchOption(_ option: SearchOption) {
        switch option {
        case .caseSensitive:
            searchCaseSensitive.toggle()
            UserDefaults.standard.set(searchCaseSensitive, forKey: "editor.search.caseSensitive")
        case .wholeWord:
            searchWholeWord.toggle()
            UserDefaults.standard.set(searchWholeWord, forKey: "editor.search.wholeWord")
        case .regex:
            searchRegex.toggle()
            UserDefaults.standard.set(searchRegex, forKey: "editor.search.regex")
        }
        performSearch()
    }

    /// Plain text is escaped; whole-word uses Unicode letter/digit
    /// boundaries (so `@foo` and Arabic words work, unlike `\b`).
    nonisolated private static func makeSearchRegex(_ query: String, caseSensitive: Bool,
                                                    wholeWord: Bool, regex: Bool) -> NSRegularExpression? {
        var pattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
        if wholeWord { pattern = #"(?<![\p{L}\p{N}_])(?:"# + pattern + #")(?![\p{L}\p{N}_])"# }
        var options: NSRegularExpression.Options = []
        if !caseSensitive { options.insert(.caseInsensitive) }
        if regex { options.insert(.anchorsMatchLines) }
        return try? NSRegularExpression(pattern: pattern, options: options)
    }

    /// nil = invalid pattern. Zero-length matches (e.g. `^`) are skipped.
    nonisolated private static func findMatches(of query: String, in text: String,
                                                caseSensitive: Bool, wholeWord: Bool, regex: Bool) -> [NSRange]? {
        guard let re = makeSearchRegex(query, caseSensitive: caseSensitive, wholeWord: wholeWord, regex: regex) else {
            return nil
        }
        var matches: [NSRange] = []
        re.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) { result, _, stop in
            guard let r = result?.range, r.length > 0 else { return }
            matches.append(r)
            if matches.count >= 100_000 { stop.pointee = true }
        }
        return matches
    }

    /// Matching runs off the main thread. `scroll: false` is used while the
    /// user is typing in the editor so the view isn't yanked to a match.
    /// `preferLocation`: select the first match at/after this offset.
    func performSearch(scroll: Bool = true, preferLocation: Int? = nil) {
        searchTask?.cancel()
        let query = searchQuery
        guard !query.isEmpty else {
            searchMatches = []
            currentMatchIndex = 0
            if searchError { searchError = false }
            triggerApplyHighlights?()
            return
        }
        let snapshot = text
        let caseSensitive = searchCaseSensitive
        let wholeWord = searchWholeWord
        let regex = searchRegex
        searchTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                NoteEditorViewModel.findMatches(of: query, in: snapshot, caseSensitive: caseSensitive,
                                                wholeWord: wholeWord, regex: regex)
            }.value
            guard !Task.isCancelled, let self, self.searchQuery == query else { return }
            let invalid = found == nil
            if self.searchError != invalid { self.searchError = invalid }
            let matches = found ?? []
            self.searchMatches = matches
            if let preferLocation {
                self.currentMatchIndex = matches.firstIndex(where: { $0.location >= preferLocation }) ?? 0
            } else if self.currentMatchIndex >= matches.count {
                self.currentMatchIndex = 0
            }
            if scroll, !matches.isEmpty { self.scrollToRange?(matches[self.currentMatchIndex]) }
            self.triggerApplyHighlights?()
        }
    }

    func nextMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % searchMatches.count
        scrollToRange?(searchMatches[currentMatchIndex])   // scroll first so the
        triggerApplyHighlights?()                           // viewport window is right
    }

    func prevMatch() {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + searchMatches.count) % searchMatches.count
        scrollToRange?(searchMatches[currentMatchIndex])
        triggerApplyHighlights?()
    }

    /// Range-level replace (no whole-document rewrite). In regex mode the
    /// replacement is a template: `$1`, `$2`… insert capture groups.
    func replaceCurrent() {
        guard ensureEditable(), currentMatchIndex < searchMatches.count else { return }
        let range = searchMatches[currentMatchIndex]
        let source = text
        let ns = source as NSString
        guard NSMaxRange(range) <= ns.length,
              let regex = Self.makeSearchRegex(searchQuery, caseSensitive: searchCaseSensitive,
                                               wholeWord: searchWholeWord, regex: searchRegex),
              let match = regex.firstMatch(in: source,
                                           options: [.withTransparentBounds, .withoutAnchoringBounds],
                                           range: NSRange(location: range.location, length: ns.length - range.location)),
              match.range == range
        else { performSearch(); return }   // matches were stale

        let replacement = searchRegex
            ? regex.replacementString(for: match, in: source, offset: 0, template: replaceQuery)
            : replaceQuery
        replaceRange(range, with: replacement, actionName: "Replace")
        updateWordCount()
        performSearch(preferLocation: range.location + (replacement as NSString).length)
        toast.show("Replaced 1 match", type: .success, duration: 2)
    }

    func replaceAll() {
        guard ensureEditable(), !searchQuery.isEmpty, !searchMatches.isEmpty,
              let regex = Self.makeSearchRegex(searchQuery, caseSensitive: searchCaseSensitive,
                                               wholeWord: searchWholeWord, regex: searchRegex)
        else { return }
        let source = text
        let matches = regex
            .matches(in: source, options: [], range: NSRange(location: 0, length: (source as NSString).length))
            .filter { $0.range.length > 0 }
        guard !matches.isEmpty else { return }

        let output = NSMutableString(string: source)
        for match in matches.reversed() {
            let replacement = searchRegex
                ? regex.replacementString(for: match, in: source, offset: 0, template: replaceQuery)
                : replaceQuery
            output.replaceCharacters(in: match.range, with: replacement)
        }
        applyUndoableEdit(output as String, actionName: "Replace All")
        updateWordCount()
        performSearch()
        let count = matches.count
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
        guard ensureEditable() else { return }
        applyUndoableEdit("", actionName: "Clear All")
        updateWordCount()
        triggerApplyHighlights?()
    }

    // MARK: Selection

    /// Currently selected text, or nil when nothing is selected.
    func selectedText() -> String? {
        guard let sel = triggerGetSelection?(), sel.length > 0 else { return nil }
        let ns = text as NSString
        guard NSMaxRange(sel) <= ns.length else { return nil }
        return ns.substring(with: sel)
    }

    private func ensureEditable() -> Bool {
        guard isReadOnly else { return true }
        toast.show("This file is read-only", type: .warning, duration: 2)
        return false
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
        UserDefaults.standard.set(Double(fontSize), forKey: "editor.fontSize")
        triggerFontUpdate?()
        toast.show("Font size: \(Int(fontSize))pt", type: .info, duration: 2)
    }

    func decreaseFontSize() {
        guard fontSize > 9 else { toast.show("Minimum font size reached", type: .info, duration: 2); return }
        fontSize -= fontSize <= 24 ? 1 : 2
        UserDefaults.standard.set(Double(fontSize), forKey: "editor.fontSize")
        triggerFontUpdate?()
        toast.show("Font size: \(Int(fontSize))pt", type: .info, duration: 2)
    }

    // MARK: Undo / Redo (forwarded to UITextView)

    func undo() { triggerUndo?() }
    func redo() { triggerRedo?() }

    // MARK: Line Tools (selection-aware)

    /// Runs `transform` on the selected lines — or the whole document when
    /// nothing is selected — as one undo step. The trailing line break stays
    /// put (sorting no longer floats a blank line to the top) and CRLF files
    /// keep CRLF. Returns nil when nothing changed.
    private func transformLines(_ actionName: String,
                                _ transform: ([String]) -> [String]) -> (before: Int, after: Int, scoped: Bool)? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let sel = triggerGetSelection?() ?? NSRange(location: 0, length: 0)
        let scoped = sel.length > 0 && NSMaxRange(sel) <= ns.length
        let range = scoped ? LineOps.lineBlock(ns, sel) : NSRange(location: 0, length: ns.length)

        let (body, term) = LineOps.splitTerminator(ns.substring(with: range))
        var lines = LineOps.splitLines(body)
        let crlf = term == "\r\n" || (lines.first.map { $0.hasSuffix("\r") } ?? false)
        if crlf { lines = lines.map(LineOps.dropCR) }

        let result = transform(lines)
        guard result != lines else { return nil }
        let joined = result.joined(separator: crlf ? "\r\n" : "\n") + term

        if scoped { replaceRange(range, with: joined, actionName: actionName, selectResult: true) }
        else      { applyUndoableEdit(joined, actionName: actionName) }
        updateWordCount()
        triggerApplyHighlights?()
        return (lines.count, result.count, scoped)
    }

    private func scopeNote(_ scoped: Bool) -> String { scoped ? " in selection" : "" }

    // MARK: Sort Lines

    func sortLines(ascending: Bool) {
        guard ensureEditable() else { return }
        let order: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        guard let r = transformLines("Sort Lines", { lines in
            lines.sorted { $0.localizedCaseInsensitiveCompare($1) == order }
        }) else {
            toast.show("Already sorted", type: .info, duration: 2)
            return
        }
        toast.show((ascending ? "Sorted A → Z" : "Sorted Z → A") + scopeNote(r.scoped), type: .success, duration: 2)
    }

    // MARK: Trim Trailing Whitespace

    func trimTrailingWhitespace() {
        guard ensureEditable() else { return }
        guard let r = transformLines("Trim Whitespace", { lines in
            lines.map(LineOps.trimTrailingBlanks)
        }) else {
            toast.show("No trailing whitespace found", type: .info, duration: 2)
            return
        }
        toast.show("Trailing whitespace removed" + scopeNote(r.scoped), type: .success, duration: 2)
    }

    // MARK: Remove Blank Lines

    func removeBlankLines() {
        guard ensureEditable() else { return }
        guard let r = transformLines("Remove Blank Lines", { lines in
            lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }) else {
            toast.show("No blank lines found", type: .info, duration: 2)
            return
        }
        let removed = r.before - r.after
        toast.show("Removed \(removed) blank line\(removed == 1 ? "" : "s")" + scopeNote(r.scoped),
                   type: .success, duration: 2)
    }

    // MARK: Remove Duplicate Lines

    func removeDuplicateLines() {
        guard ensureEditable() else { return }
        guard let r = transformLines("Remove Duplicates", { lines in
            var seen = Set<String>()
            return lines.filter { seen.insert($0).inserted }
        }) else {
            toast.show("No duplicate lines found", type: .info, duration: 2)
            return
        }
        let removed = r.before - r.after
        toast.show("Removed \(removed) duplicate line\(removed == 1 ? "" : "s")" + scopeNote(r.scoped),
                   type: .success, duration: 2)
    }

    // MARK: Move Line / Toggle Comment

    func moveLine(up: Bool) {
        guard ensureEditable() else { return }
        triggerMoveLine?(up)
    }

    func toggleComment() {
        guard ensureEditable() else { return }
        triggerToggleComment?()
    }

    // MARK: View Toggles

    func toggleWordWrap() {
        wordWrap.toggle()
        UserDefaults.standard.set(wordWrap, forKey: "editor.wordWrap")
        triggerSetWordWrap?(wordWrap)
        toast.show(wordWrap ? "Word wrap on" : "Word wrap off", type: .info, duration: 2)
    }

    func toggleLineNumbers() {
        showLineNumbers.toggle()
        UserDefaults.standard.set(showLineNumbers, forKey: "editor.lineNumbers")
        triggerSetLineNumbers?(showLineNumbers)
        toast.show(showLineNumbers ? "Line numbers on" : "Line numbers off", type: .info, duration: 2)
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
