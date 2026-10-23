//
//  NoteEditorModels.swift
//  Grim
//
//  State & logic: toasts, text metrics, stats, theme, NoteEditorViewModel (file I/O, search, undoable edits, draft autosave).
//  Part of the note editor: NoteEditorModels.swift · NoteEditorUIKit.swift · NoteControllerView.swift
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
    private var hasLoaded = false

    // ── Encoding / read-only ──────────────────────────────────────────────
    @Published private(set) var encoding: EditorEncoding = .utf8
    @Published private(set) var isReadOnly: Bool = false
    private var fileBOM = Data()
    private var encodingChanged = false
    var triggerSetEditable: ((Bool) -> Void)?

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

    /// True once the buffer has been edited since load/save.
    @Published var isDirty: Bool = false

    // ── Search ────────────────────────────────────────────────────────────
    @Published var searchQuery: String = ""
    @Published var replaceQuery: String = ""
    @Published var isSearchVisible: Bool = false
    @Published var searchMatches: [NSRange] = []
    @Published var currentMatchIndex: Int = 0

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

    // ── Font size ─────────────────────────────────────────────────────────
    @Published var fontSize: CGFloat = 16

    // ── Word wrap ─────────────────────────────────────────────────────────
    @Published var wordWrap: Bool = false

    // ── Toast ─────────────────────────────────────────────────────────────
    let toast = ToastManager()

    // ── UIKit callbacks (wired up in makeUIView) ──────────────────────────
    /// Pushes `text` into the UITextView after an external edit.
    var triggerSyncText: (() -> Void)?
    /// Replaces the whole document THROUGH the undo manager (sort, trim,
    /// replace-all…). `triggerSyncText` is for load only and clears undo.
    var triggerReplaceDocument: ((_ newText: String, _ actionName: String) -> Void)?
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

    func save() {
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

    /// Matching runs off the main thread. `scroll: false` is used while the
    /// user is typing in the editor so the view isn't yanked to a match.
    func performSearch(scroll: Bool = true) {
        searchTask?.cancel()
        let query = searchQuery
        guard !query.isEmpty else {
            searchMatches = []
            currentMatchIndex = 0
            triggerApplyHighlights?()
            return
        }
        let snapshot = text
        searchTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                NoteEditorViewModel.findMatches(of: query, in: snapshot)
            }.value
            guard !Task.isCancelled, let self, self.searchQuery == query else { return }
            self.searchMatches = found
            if self.currentMatchIndex >= found.count { self.currentMatchIndex = 0 }
            if scroll, !found.isEmpty { self.scrollToRange?(found[self.currentMatchIndex]) }
            self.triggerApplyHighlights?()
        }
    }

    nonisolated private static func findMatches(of query: String, in text: String) -> [NSRange] {
        let ns = text as NSString
        var matches: [NSRange] = []
        var location = 0
        while location < ns.length {
            let found = ns.range(of: query, options: .caseInsensitive,
                                 range: NSRange(location: location, length: ns.length - location))
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found)
            location = found.location + found.length
        }
        return matches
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

    func replaceCurrent() {
        guard !searchMatches.isEmpty,
              let swiftRange = Range(searchMatches[currentMatchIndex], in: text) else { return }
        var edited = text
        edited.replaceSubrange(swiftRange, with: replaceQuery)
        applyUndoableEdit(edited, actionName: "Replace")
        updateWordCount()
        performSearch()
        toast.show("Replaced 1 match", type: .success, duration: 2)
    }

    func replaceAll() {
        guard !searchQuery.isEmpty, !searchMatches.isEmpty else { return }
        let count = searchMatches.count
        let edited = (text as NSString).replacingOccurrences(
            of: searchQuery, with: replaceQuery,
            options: .caseInsensitive,
            range: NSRange(location: 0, length: (text as NSString).length)
        )
        applyUndoableEdit(edited, actionName: "Replace All")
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
        applyUndoableEdit("", actionName: "Clear All")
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
        applyUndoableEdit(sorted.joined(separator: "\n"), actionName: "Sort Lines")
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
        applyUndoableEdit(trimmed, actionName: "Trim Whitespace")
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
        applyUndoableEdit(filtered.joined(separator: "\n"), actionName: "Remove Blank Lines")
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
        applyUndoableEdit(unique.joined(separator: "\n"), actionName: "Remove Duplicates")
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
