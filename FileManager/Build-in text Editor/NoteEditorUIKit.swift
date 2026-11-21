//
//  NoteEditorUIKit.swift
//  Grim
//
//  UIKit layer: undoable edits, smart lists, StableTextView, line-number gutter,
//  container, keyboard accessory, UIViewRepresentable + Coordinator.
//  Part of the note editor: NoteEditorModels.swift · NoteEditorUIKit.swift · NoteControllerView.swift · NoteEditorSyntax.swift
//

import SwiftUI
import UIKit

// MARK: - Undoable programmatic edits

extension UITextView {
    /// Replaces `range` with `string` as ONE undo step (redo works because the
    /// inverse registers itself while undoing), updates the selection, and
    /// notifies the delegate exactly as a typed edit would.
    /// Direct `textStorage` edits bypass UITextView's undo manager — that is
    /// why indent / duplicate / sort etc. used to be un-undoable.
    func performUndoableReplace(_ range: NSRange,
                                with string: String,
                                selection: NSRange? = nil,
                                actionName: String? = nil) {
        guard range.location >= 0, NSMaxRange(range) <= textStorage.length else { return }
        let previousText      = textStorage.attributedSubstring(from: range).string
        let previousSelection = selectedRange
        let newLength         = (string as NSString).length

        textStorage.replaceCharacters(in: range, with: string)
        let inserted = NSRange(location: range.location, length: newLength)
        selectedRange = selection ?? NSRange(location: range.location + newLength, length: 0)

        undoManager?.registerUndo(withTarget: self) { tv in
            tv.performUndoableReplace(inserted, with: previousText,
                                      selection: previousSelection, actionName: actionName)
        }
        if let actionName { undoManager?.setActionName(actionName) }
        delegate?.textViewDidChange?(self)
    }
}

// MARK: - BracketPairing

/// Auto-pairs `() [] {} "" '' ``` and handles the matching "type-over" and
/// "backspace deletes the pair" behaviours. Only reacts to single typed
/// characters, never to paste or IME composition.
enum BracketPairing {
    private static let closers: [unichar: unichar] = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D]   // ( [ {
    private static let closerSet: Set<unichar>      = [0x29, 0x5D, 0x7D]                      // ) ] }
    private static let quotes: Set<unichar>         = [0x22, 0x27, 0x60]                      // " ' `

    private static func isWordChar(_ u: unichar) -> Bool {
        guard let scalar = UnicodeScalar(u) else { return false }
        return u == 0x5F || CharacterSet.alphanumerics.contains(scalar)
    }

    /// Returns false when it handled the edit itself.
    static func process(textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard textView.markedTextRange == nil else { return true }
        let ns = textView.textStorage.string as NSString
        let length = ns.length

        // Backspace between an empty pair → remove both characters.
        if text.isEmpty {
            if range.length == 1, range.location + 1 < length {
                let prev = ns.character(at: range.location)
                let next = ns.character(at: range.location + 1)
                if closers[prev] == next || (quotes.contains(prev) && prev == next) {
                    textView.performUndoableReplace(NSRange(location: range.location, length: 2),
                                                    with: "", actionName: "Delete Pair")
                    return false
                }
            }
            return true
        }

        let typedNS = text as NSString
        guard typedNS.length == 1 else { return true }
        let typed = typedNS.character(at: 0)
        let next: unichar? = NSMaxRange(range) < length ? ns.character(at: NSMaxRange(range)) : nil
        let prev: unichar? = range.location > 0 ? ns.character(at: range.location - 1) : nil

        // Typing a closer that is already there → step over it.
        if range.length == 0, let n = next, n == typed,
           closerSet.contains(typed) || quotes.contains(typed) {
            textView.selectedRange = NSRange(location: range.location + 1, length: 0)
            return false
        }

        let closer: unichar
        if let c = closers[typed]      { closer = c }
        else if quotes.contains(typed) { closer = typed }
        else                           { return true }
        let closeString = String(utf16CodeUnits: [closer], count: 1)

        // Selection → wrap it, keep it selected.
        if range.length > 0 {
            let selected = ns.substring(with: range)
            textView.performUndoableReplace(
                range, with: text + selected + closeString,
                selection: NSRange(location: range.location + 1, length: (selected as NSString).length),
                actionName: "Wrap Selection")
            return false
        }

        // Don't pair in front of a word (`foo|bar`), nor a quote after one (`don't`).
        if let n = next, isWordChar(n) { return true }
        if quotes.contains(typed), let p = prev, isWordChar(p) { return true }

        textView.performUndoableReplace(range, with: text + closeString,
                                        selection: NSRange(location: range.location + 1, length: 0),
                                        actionName: "Insert Pair")
        return false
    }
}

// MARK: - SmartListProcessor

/// Intercepts Return key in UITextView to provide auto-incrementing
/// ordered lists and bullet continuation.
struct SmartListProcessor {

    // Ordered prefixes: 1., 1), 1-  (number + delimiter + REQUIRED space)
    private static let orderedPattern = #"^(\s*)(\d+)([-.)])(\s+)(.*)$"#
    // Unordered prefixes: - * • + ◦ ▸ → › – — ○ ● ✓ ✗  (bullet + REQUIRED space)
    private static let unorderedPattern = #"^(\s*)([-*•+◦▸→›–—○●✓✗])(\s+)(.*)$"#

    // Compiled once — previously rebuilt several times on every Return press.
    private static let orderedRegex   = try! NSRegularExpression(pattern: orderedPattern)
    private static let unorderedRegex = try! NSRegularExpression(pattern: unorderedPattern)

    static func process(textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String, autoIndent: Bool = true) -> Bool {
        guard text == "\n" else { return true }

        let nsText = textView.text as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: range.location, length: 0))
        let line = nsText.substring(with: lineRange)
        // lineRange includes the trailing newline if present; strip it for matching
        let lineContent = line.hasSuffix("\n") ? String(line.dropLast()) : line

        // Check ordered list
        if let ordered = matchOrdered(lineContent), ordered.content.isEmpty {
            // Empty ordered item → remove prefix and exit list
            removePrefix(from: textView, lineRange: lineRange, regex: orderedRegex, lineContent: lineContent)
            return false
        } else if let ordered = matchOrdered(lineContent) {
            let nextPrefix = "\(ordered.indent)\(ordered.number + 1)\(ordered.delimiter) "
            let insertion = "\n" + nextPrefix
            textView.performUndoableReplace(range, with: insertion, actionName: "New Line")
            return false
        }

        // Check unordered list
        if let unordered = matchUnordered(lineContent), unordered.content.isEmpty {
            removePrefix(from: textView, lineRange: lineRange, regex: unorderedRegex, lineContent: lineContent)
            return false
        } else if let unordered = matchUnordered(lineContent) {
            let nextPrefix = "\(unordered.indent)\(unordered.bullet) "
            let insertion = "\n" + nextPrefix
            textView.performUndoableReplace(range, with: insertion, actionName: "New Line")
            return false
        }

        return autoIndent
            ? applyAutoIndent(textView: textView, nsText: nsText, range: range,
                              lineRange: lineRange, lineContent: lineContent)
            : true
    }

    // MARK: Helpers

    /// Return on a plain line: carry the line's leading whitespace. After an
    /// opening `{ ( [` add one indent level, and if the matching closer sits
    /// right after the caret, drop it onto its own line:
    ///     foo {|}   →   foo {
    ///                       |
    ///                   }
    private static func applyAutoIndent(textView: UITextView, nsText: NSString, range: NSRange,
                                        lineRange: NSRange, lineContent: String) -> Bool {
        let line = lineContent as NSString
        var indentLen = 0
        while indentLen < line.length {
            let c = line.character(at: indentLen)
            if c == 0x20 || c == 0x09 { indentLen += 1 } else { break }
        }
        // Caret inside the indentation → only carry what's left of the caret.
        indentLen = min(indentLen, max(0, range.location - lineRange.location))
        let indent = line.substring(to: indentLen)
        let unit   = "    "

        let before: unichar? = range.location > 0 ? nsText.character(at: range.location - 1) : nil
        let afterIndex = NSMaxRange(range)
        let after: unichar?  = afterIndex < nsText.length ? nsText.character(at: afterIndex) : nil
        let closers: [unichar: unichar] = [0x7B: 0x7D, 0x28: 0x29, 0x5B: 0x5D]   // { } ( ) [ ]

        if let b = before, let closer = closers[b] {
            if let a = after, a == closer {
                let middle = "\n" + indent + unit
                textView.performUndoableReplace(
                    range, with: middle + "\n" + indent,
                    selection: NSRange(location: range.location + (middle as NSString).length, length: 0),
                    actionName: "New Line")
            } else {
                textView.performUndoableReplace(range, with: "\n" + indent + unit, actionName: "New Line")
            }
            return false
        }
        guard !indent.isEmpty else { return true }   // nothing to carry → let UIKit insert "\n"
        textView.performUndoableReplace(range, with: "\n" + indent, actionName: "New Line")
        return false
    }

    private static func removePrefix(from textView: UITextView, lineRange: NSRange, regex: NSRegularExpression, lineContent: String) {
        let matchRange = NSRange(location: 0, length: lineContent.utf16.count)
        guard let match = regex.firstMatch(in: lineContent, options: [], range: matchRange) else { return }

        // The full match covers indent + marker + spaces; remove it
        let deleteRange = NSRange(location: lineRange.location, length: match.range.length)
        textView.performUndoableReplace(deleteRange, with: "", actionName: "Remove List Marker")
    }

    private static func matchOrdered(_ line: String) -> (indent: String, number: Int, delimiter: String, content: String)? {
        let regex = orderedRegex
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, options: [], range: range) else { return nil }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        guard let number = Int((line as NSString).substring(with: match.range(at: 2))) else { return nil }
        let delimiter = (line as NSString).substring(with: match.range(at: 3))
        let content = (line as NSString).substring(with: match.range(at: 5))
        return (indent, number, delimiter, content)
    }

    private static func matchUnordered(_ line: String) -> (indent: String, bullet: String, content: String)? {
        let regex = unorderedRegex
        let range = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, options: [], range: range) else { return nil }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        let bullet = (line as NSString).substring(with: match.range(at: 2))
        let content = (line as NSString).substring(with: match.range(at: 4))
        return (indent, bullet, content)
    }
}

// MARK: - StableTextView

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
final class StableTextView: UITextView {
    enum KeyAction { case moveLineUp, moveLineDown, toggleComment }

    /// Hardware-keyboard shortcuts: ⌥↑ / ⌥↓ move line, ⌘/ toggle comment.
    var onKeyAction: ((KeyAction) -> Void)?

    private var isProgrammaticScroll = false

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        // While a Writing Tools session runs, the system needs to scroll to
        // the text it is rewriting — let those calls through (animated).
        if systemNeedsScroll {
            super.scrollRectToVisible(rect, animated: animated)
            return
        }
        guard isProgrammaticScroll else { return }
        super.scrollRectToVisible(rect, animated: false)
    }

    private var systemNeedsScroll: Bool {
        if #available(iOS 18.0, *) { return isWritingToolsActive }
        return false
    }

    /// Explicitly scrolls to make `range` (defaults to the current
    /// selection, i.e. the caret) visible. This is the ONLY sanctioned way
    /// content should auto-scroll in response to the caret/selection.
    func revealCaret(_ range: NSRange? = nil) {
        isProgrammaticScroll = true
        scrollRangeToVisible(range ?? selectedRange)
        isProgrammaticScroll = false
    }

    // MARK: Hardware keyboard

    private lazy var editorKeyCommands: [UIKeyCommand] = {
        let up = UIKeyCommand(title: "Move Line Up",
                              action: #selector(StableTextView.handleEditorKey(_:)),
                              input: UIKeyCommand.inputUpArrow, modifierFlags: .alternate)
        let down = UIKeyCommand(title: "Move Line Down",
                                action: #selector(StableTextView.handleEditorKey(_:)),
                                input: UIKeyCommand.inputDownArrow, modifierFlags: .alternate)
        let comment = UIKeyCommand(title: "Toggle Comment",
                                   action: #selector(StableTextView.handleEditorKey(_:)),
                                   input: "/", modifierFlags: .command)
        let commands = [up, down, comment]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }()

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + editorKeyCommands
    }

    @objc private func handleEditorKey(_ command: UIKeyCommand) {
        switch command.input ?? "" {
        case UIKeyCommand.inputUpArrow:   onKeyAction?(.moveLineUp)
        case UIKeyCommand.inputDownArrow: onKeyAction?(.moveLineDown)
        case "/":                         onKeyAction?(.toggleComment)
        default:                          break
        }
    }
}

// MARK: - LineNumberGutterView

/// Draws line numbers for the visible line fragments only. Lives OUTSIDE the
/// text view, so horizontal scrolling in no-wrap mode never moves it.
/// Wrapped continuation fragments get no number.
final class LineNumberGutterView: UIView {
    weak var textView: UITextView?
    var lineIndex: LineIndex?

    /// 0-based caret line, drawn highlighted.
    var currentLine = 0 {
        didSet { if currentLine != oldValue { setNeedsDisplay() } }
    }

    private(set) var preferredWidth: CGFloat = 0

    private var textFont   = UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
    private var numberFont = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private var digitWidth: CGFloat = 8
    private var digits = 0
    private var normalAttributes: [NSAttributedString.Key: Any] = [:]
    private var activeAttributes: [NSAttributedString.Key: Any] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorTheme.gutter
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
        updateMetrics(font: textFont)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    /// Call when the editor font changes. Returns true if the width changed.
    @discardableResult
    func updateMetrics(font: UIFont) -> Bool {
        textFont   = font
        numberFont = .monospacedDigitSystemFont(ofSize: max(9, (font.pointSize * 0.8).rounded()), weight: .regular)
        digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        normalAttributes = [.font: numberFont, .foregroundColor: EditorTheme.lineNumber]
        activeAttributes = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: numberFont.pointSize, weight: .semibold),
            .foregroundColor: EditorTheme.lineNumberActive,
        ]
        digits = 0   // force a width recompute
        setNeedsDisplay()
        return recomputeWidth()
    }

    /// Call when the line count may have changed. Returns true if the width changed.
    @discardableResult
    func recomputeWidth() -> Bool {
        let count = max(3, String(lineIndex?.lineCount ?? 1).count)
        guard count != digits else { return false }
        digits = count
        let width = ceil(CGFloat(count) * digitWidth + 16)
        guard width != preferredWidth else { return false }
        preferredWidth = width
        return true
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(EditorTheme.gutter.cgColor)
        ctx.fill(rect)
        ctx.setFillColor(EditorTheme.gutterBorder.cgColor)
        ctx.fill(CGRect(x: bounds.width - 0.5, y: rect.minY, width: 0.5, height: rect.height))

        guard let tv = textView, let index = lineIndex, bounds.width > 0 else { return }
        let lm      = tv.layoutManager
        let tc      = tv.textContainer
        let inset   = tv.textContainerInset
        let offsetY = tv.contentOffset.y
        let current = currentLine
        let right   = bounds.width - 8

        // Gutter y  ==  container y + inset.top - contentOffset.y
        let visible = CGRect(x: 0, y: offsetY - inset.top + rect.minY,
                             width: tc.size.width, height: rect.height)

        func drawNumber(_ line: Int, baseline: CGFloat) {
            let label = String(line + 1) as NSString
            let isActive = line == current
            let attrs = isActive ? activeAttributes : normalAttributes
            let width = isActive
                ? label.size(withAttributes: attrs).width
                : CGFloat(label.length) * digitWidth
            let y = baseline + inset.top - offsetY - numberFont.ascender
            label.draw(at: CGPoint(x: right - width, y: y), withAttributes: attrs)
        }

        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        if glyphs.length > 0 {
            lm.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, fragmentGlyphs, _ in
                let charIndex = lm.characterIndexForGlyph(at: fragmentGlyphs.location)
                guard index.isLineStart(charIndex) else { return }   // wrapped continuation
                let baseline = fragment.minY + lm.location(forGlyphAt: fragmentGlyphs.location).y
                drawNumber(index.line(containing: charIndex), baseline: baseline)
            }
        }

        // Empty last line (after a trailing newline, or an empty document).
        let extra = lm.extraLineFragmentRect
        if extra.height > 0 {
            drawNumber(index.lineCount - 1, baseline: extra.minY + textFont.ascender)
        }
    }
}

// MARK: - EditorContainerView

/// UIView subclass that holds the gutter and the main UITextView.
final class EditorContainerView: UIView {
    let gutter = LineNumberGutterView()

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
        // Plain-text editor: ask Writing Tools for plain-text results only
        // (no lists/tables/rich text). Behavior is switched by the view
        // model's toggle in makeUIView.
        if #available(iOS 18.0, *) {
            tv.allowedWritingToolsResultOptions = [.plainText]
        }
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

    private lazy var gutterWidth = gutter.widthAnchor.constraint(equalToConstant: 0)
    private(set) var showsLineNumbers = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorTheme.background
        setupLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    private func setupLayout() {
        gutter.translatesAutoresizingMaskIntoConstraints   = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        addSubview(gutter)
        gutter.textView = textView
        NSLayoutConstraint.activate([
            gutter.topAnchor.constraint(equalTo: topAnchor),
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            gutterWidth,

            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func setLineNumbersVisible(_ visible: Bool) {
        showsLineNumbers = visible
        gutter.isHidden = !visible
        applyGutterWidth()
    }

    func applyGutterWidth() {
        let width = showsLineNumbers ? gutter.preferredWidth : 0
        if gutterWidth.constant != width { gutterWidth.constant = width }
        gutter.setNeedsDisplay()
    }
}

// MARK: - KeyboardAccessoryView

/// A horizontally-scrollable row of quick-insert keys shown above the software keyboard.
/// Buttons call back via `onInsert(text:moveCursorBack:)`:
/// - `text`           — the string to insert at the cursor
/// - `moveCursorBack` — when true, cursor lands *between* the pair (e.g. `(|)`)
final class KeyboardAccessoryView: UIInputView {

    enum Action { case moveLineUp, moveLineDown, toggleComment }

    var onInsert: ((_ text: String, _ moveCursorBack: Bool) -> Void)?

    /// Called when the user taps the dedicated dismiss-keyboard button.
    var onDismiss: (() -> Void)?

    // Callbacks for cursor nudging (no text insert).
    var onMoveCursor: ((_ offset: Int) -> Void)?

    /// Line actions (move up / down, toggle comment).
    var onAction: ((Action) -> Void)?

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

    private let actionKeys: [(symbol: String, action: Action, label: String)] = [
        ("arrow.up.square",   .moveLineUp,    "Move line up"),
        ("arrow.down.square", .moveLineDown,  "Move line down"),
        ("slash.circle",      .toggleComment, "Toggle comment"),
    ]

    // Arrow keys use nil insert — handled separately.
    private let scrollView  = UIScrollView()
    private let stackView   = UIStackView()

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

        let arrowLabels: Set<String> = ["←", "→"]

        for (label, insert, moveCursorBack) in keys {
            // Divider before arrow keys.
            if label == "←" { stackView.addArrangedSubview(makeDivider()) }

            let btn = makeKey(label: label,
                              insert: insert,
                              moveCursorBack: moveCursorBack,
                              isArrow: arrowLabels.contains(label))
            stackView.addArrangedSubview(btn)
        }

        // Line actions after the arrows.
        stackView.addArrangedSubview(makeDivider())
        for item in actionKeys {
            stackView.addArrangedSubview(makeActionKey(symbol: item.symbol, action: item.action, label: item.label))
        }
    }

    private func makeDivider() -> UIView {
        let divider = UIView()
        divider.backgroundColor = UIColor(white: 0.35, alpha: 1)
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return divider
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

    private func makeActionKey(symbol: String, action: Action, label: String) -> UIButton {
        var config                     = UIButton.Configuration.filled()
        config.image                   = UIImage(systemName: symbol,
                                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        config.baseForegroundColor     = .white
        config.baseBackgroundColor     = UIColor(white: 0.22, alpha: 1)
        config.contentInsets           = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        config.cornerStyle             = .fixed
        config.background.cornerRadius = 6

        let btn = UIButton(configuration: config)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.accessibilityLabel = label
        btn.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onAction?(action)
        }, for: .touchUpInside)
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
    // Plain reference (not @ObservedObject): the representable must not be
    // invalidated by every @Published change in the view model.
    let viewModel: NoteEditorViewModel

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
        viewModel.scrollToRange = { [weak container, weak coordinator] range in
            (container?.textView as? StableTextView)?.revealCaret(range)
            coordinator?.refreshViewportHighlights()
        }
        viewModel.triggerSelectAll = { [weak container] in
            container?.textView.becomeFirstResponder()
            container?.textView.selectAll(nil)
        }
        viewModel.triggerGetSelection = { [weak container] in
            container?.textView.selectedRange ?? NSRange(location: 0, length: 0)
        }
        viewModel.triggerGoToLine = { [weak container, weak coordinator] lineNumber in
            guard let tv = container?.textView, let coordinator else { return }
            // O(log n) via the line index (was a full lineRange walk).
            let starts = coordinator.lineIndex.starts
            let location = starts[min(max(lineNumber, 1), starts.count) - 1]
            let range = NSRange(location: min(location, tv.textStorage.length), length: 0)
            tv.selectedRange = range
            (tv as? StableTextView)?.revealCaret(range)
            tv.becomeFirstResponder()
            coordinator.refreshViewportHighlights()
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
            let font = UIFont.monospacedSystemFont(ofSize: coordinator.viewModel.fontSize, weight: .regular)
            // Colors are attribute-only edits, so a font change needs no re-highlight.
            container.textView.font = font
            container.gutter.updateMetrics(font: font)
            container.applyGutterWidth()
        }

        // External edits (sort, trim, replace-all, clear, file load…) are
        // pushed imperatively — and applied even while the keyboard is up,
        // which the old `isUserEditing` guard silently skipped.
        viewModel.triggerReplaceDocument = { [weak container] newText, actionName in
            guard let tv = container?.textView else { return }
            let saved     = tv.selectedRange
            let newLength = (newText as NSString).length
            tv.performUndoableReplace(NSRange(location: 0, length: tv.textStorage.length),
                                      with: newText,
                                      selection: NSRange(location: min(saved.location, newLength), length: 0),
                                      actionName: actionName)
        }

        // Range-level edit (replace one match, selection-scoped line tools):
        // keeps scroll position and a small undo record.
        viewModel.triggerReplaceRange = { [weak container] range, string, actionName, selectResult in
            guard let tv = container?.textView, NSMaxRange(range) <= tv.textStorage.length else { return }
            let length = (string as NSString).length
            tv.performUndoableReplace(range, with: string,
                                      selection: selectResult ? NSRange(location: range.location, length: length) : nil,
                                      actionName: actionName)
        }

        viewModel.triggerSyncText = { [weak container, weak coordinator] in
            guard let tv = container?.textView, let coordinator else { return }
            let newText     = coordinator.viewModel.text
            let savedRange  = tv.selectedRange
            let savedOffset = tv.contentOffset
            coordinator.cancelPendingHighlight()
            tv.text = newText
            tv.undoManager?.removeAllActions()   // load/reset: stale ranges must not be undoable
            let length = tv.textStorage.length
            tv.selectedRange = NSRange(location: min(savedRange.location, length), length: 0)
            tv.layoutIfNeeded()
            let maxY = max(-tv.adjustedContentInset.top,
                           tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom)
            tv.contentOffset = CGPoint(x: 0, y: min(savedOffset.y, maxY))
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
            tv.performUndoableReplace(NSRange(location: insertAt, length: 0), with: insertion,
                                      actionName: "Duplicate Line")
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
            tv.performUndoableReplace(effectiveRange, with: replacement,
                                      selection: NSRange(location: effectiveRange.location,
                                                         length: (replacement as NSString).length),
                                      actionName: "Toggle Case")
        }

        viewModel.triggerInsertText = { [weak container] string in
            guard let tv = container?.textView else { return }
            tv.performUndoableReplace(tv.selectedRange, with: string, actionName: "Insert")
        }

        viewModel.triggerIndent = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText  = tv.textStorage.string as NSString
            let block   = LineOps.lineBlock(nsText, tv.selectedRange)
            var lines   = LineOps.splitLines(nsText.substring(with: block))
            let trailing = lines.last == "" && lines.count > 1
            if trailing { lines.removeLast() }
            let result  = (trailing
                ? lines.map { "    " + $0 }.joined(separator: "\n") + "\n"
                : lines.map { "    " + $0 }.joined(separator: "\n"))
            tv.performUndoableReplace(block, with: result,
                                      selection: NSRange(location: block.location, length: (result as NSString).length),
                                      actionName: "Indent")
        }

        viewModel.triggerOutdent = { [weak container] in
            guard let tv = container?.textView else { return }
            let nsText  = tv.textStorage.string as NSString
            let block   = LineOps.lineBlock(nsText, tv.selectedRange)
            var lines   = LineOps.splitLines(nsText.substring(with: block))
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
            tv.performUndoableReplace(block, with: result,
                                      selection: NSRange(location: block.location, length: (result as NSString).length),
                                      actionName: "Outdent")
        }

        viewModel.triggerMoveLine = { [weak container] up in
            guard let tv = container?.textView,
                  let edit = LineOps.moveLines(tv.textStorage.string as NSString, tv.selectedRange, up: up)
            else { return }
            tv.performUndoableReplace(edit.range, with: edit.text, selection: edit.selection,
                                      actionName: up ? "Move Line Up" : "Move Line Down")
        }

        viewModel.triggerToggleComment = { [weak container, weak coordinator] in
            guard let tv = container?.textView, let coordinator,
                  let edit = LineOps.toggleComment(tv.textStorage.string as NSString, tv.selectedRange,
                                                   style: coordinator.viewModel.language.commentStyle)
            else { return }
            tv.performUndoableReplace(edit.range, with: edit.text, selection: edit.selection,
                                      actionName: "Toggle Comment")
        }

        let applyWordWrap: (Bool) -> Void = { [weak container] wrap in
            guard let container else { return }
            let tv = container.textView
            if wrap {
                tv.textContainer.widthTracksTextView = true
                tv.textContainer.size = CGSize(width: tv.bounds.width, height: CGFloat.greatestFiniteMagnitude)
                tv.textContainer.lineBreakMode    = .byWordWrapping
                tv.showsHorizontalScrollIndicator = false
                tv.setContentOffset(CGPoint(x: 0, y: tv.contentOffset.y), animated: false)
            } else {
                tv.textContainer.widthTracksTextView = false
                tv.textContainer.size = CGSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
                tv.textContainer.lineBreakMode    = .byClipping
                tv.showsHorizontalScrollIndicator = true
            }
            // Container geometry change already invalidates layout; no full
            // ensureLayout (that forced end-to-end layout on large files).
            container.gutter.setNeedsDisplay()
        }
        viewModel.triggerSetWordWrap = applyWordWrap

        viewModel.triggerSetLineNumbers = { [weak container] visible in
            container?.setLineNumbersVisible(visible)
        }

        // Shared dispatch for accessory buttons and hardware shortcuts.
        let lineAction: (_ up: Bool?) -> Void = { [weak coordinator] up in
            guard let vm = coordinator?.viewModel else { return }
            if let up { vm.moveLine(up: up) } else { vm.toggleComment() }
        }

        // Keyboard Input Accessory View
        let accessory = KeyboardAccessoryView()
        accessory.onInsert = { [weak container] text, moveCursorBack in
            guard let tv = container?.textView else { return }
            let range = tv.selectedRange
            let insertedLen = (text as NSString).length
            // When moveCursorBack is true, place cursor between the pair.
            let cursorOffset = moveCursorBack ? insertedLen / 2 : insertedLen
            tv.performUndoableReplace(range, with: text,
                                      selection: NSRange(location: range.location + cursorOffset, length: 0),
                                      actionName: "Insert")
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
        accessory.onAction = { action in
            switch action {
            case .moveLineUp:    lineAction(true)
            case .moveLineDown:  lineAction(false)
            case .toggleComment: lineAction(nil)
            }
        }
        container.textView.inputAccessoryView = accessory

        (container.textView as? StableTextView)?.onKeyAction = { action in
            switch action {
            case .moveLineUp:    lineAction(true)
            case .moveLineDown:  lineAction(false)
            case .toggleComment: lineAction(nil)
            }
        }

        // Seed initial content. The font is set here (not by the highlighter,
        // which no longer touches textStorage attributes).
        let font = UIFont.monospacedSystemFont(ofSize: viewModel.fontSize, weight: .regular)
        container.textView.font = font
        container.textView.isEditable = !viewModel.isReadOnly
        viewModel.triggerSetEditable = { [weak container] editable in
            container?.textView.isEditable = editable
        }
        let applyWritingTools: (Bool) -> Void = { [weak container] enabled in
            guard #available(iOS 18.0, *) else { return }
            container?.textView.writingToolsBehavior = enabled ? .complete : .none
        }
        applyWritingTools(viewModel.writingTools)
        viewModel.triggerSetWritingTools = applyWritingTools
        container.textView.text = viewModel.text
        coordinator.applyHighlights()
        coordinator.attachLineIndex()
        container.gutter.updateMetrics(font: font)
        container.gutter.recomputeWidth()
        container.setLineNumbersVisible(viewModel.showLineNumbers)
        if viewModel.wordWrap { applyWordWrap(true) }
        coordinator.registerKeyboardObservers()

        return container
    }

    func updateUIView(_ uiView: EditorContainerView, context: Context) {
        // Intentionally empty. Text flows ViewModel → UITextView through
        // `viewModel.triggerSyncText` (fired only on real external edits) and
        // UITextView → ViewModel through the delegate. Doing a full-document
        // String comparison here on every SwiftUI invalidation (every
        // selection tick, toast, search update…) was O(n) main-thread work.
    }

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    // MARK: Coordinator

    final class Coordinator: NSObject, UITextViewDelegate {
        weak var container: EditorContainerView?
        let viewModel: NoteEditorViewModel
        /// Line starts for the gutter and Go to Line; updated incrementally.
        let lineIndex = LineIndex()
        private var highlightTimer: Timer?
        private var wordCountTimer: Timer?
        private var selectionTimer: Timer?
        // Bumped whenever the text changes or a new pass starts; a background
        // pass only applies its result if this still matches.
        private var highlightGeneration = 0
        /// Range that received highlight attributes on the previous pass, so the
        /// next pass can reset it without touching the rest of a large document.
        private var lastHighlightedRange = NSRange(location: 0, length: 0)
        private var selectionGeneration = 0
        private var keyboardObservers: [NSObjectProtocol] = []
        private var storageObserver: NSObjectProtocol?
        private var lastGutterOffsetY: CGFloat = .nan

        /// Documents up to this many UTF-16 units are highlighted in full.
        /// Larger ones are highlighted only around the viewport (and
        /// re-highlighted when scrolling settles).
        private static let fullHighlightLimit = 60_000
        private static let highlightMargin    = 6_000

        init(viewModel: NoteEditorViewModel) { self.viewModel = viewModel }

        deinit {
            highlightTimer?.invalidate()
            wordCountTimer?.invalidate()
            selectionTimer?.invalidate()
            keyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
            if let storageObserver { NotificationCenter.default.removeObserver(storageObserver) }
        }

        // MARK: Line index / gutter

        /// Builds the index once, then keeps it in sync from every character
        /// edit (typing, undo, programmatic replace, file load).
        func attachLineIndex() {
            guard let container else { return }
            let storage = container.textView.textStorage
            lineIndex.rebuild(storage.string as NSString)
            container.gutter.lineIndex = lineIndex
            if let storageObserver { NotificationCenter.default.removeObserver(storageObserver) }
            storageObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: storage, queue: nil
            ) { [weak self] note in
                // Posted synchronously inside processEditing, so editedRange /
                // changeInLength are still valid. Attribute-only passes
                // (the highlighter) are ignored.
                guard let self, let storage = note.object as? NSTextStorage,
                      storage.editedMask.contains(.editedCharacters) else { return }
                self.lineIndex.apply(editedRange: storage.editedRange,
                                     delta: storage.changeInLength,
                                     in: storage.mutableString)
                self.lineCountDidChange()
            }
        }

        private func lineCountDidChange() {
            guard let container else { return }
            if container.gutter.recomputeWidth() { container.applyGutterWidth() }
            container.gutter.setNeedsDisplay()
        }

        // MARK: UITextViewDelegate

        func textViewDidEndEditing(_ textView: UITextView) {
            viewModel.editorDidChange(textView.text ?? "")
            viewModel.updateWordCount()
            scheduleHighlight(delay: 0.1)
        }

        func textViewDidChange(_ textView: UITextView) {
            // Mid Writing Tools session the system streams many edits: only
            // keep the model in sync; highlight / word count / caret-follow
            // all run once in textViewWritingToolsDidEnd.
            if #available(iOS 18.0, *), textView.isWritingToolsActive {
                highlightGeneration &+= 1
                viewModel.editorDidChange(textView.text ?? "")
                return
            }
            // Invalidate any in-flight highlight pass: its ranges were
            // computed against the previous text.
            highlightGeneration &+= 1
            // Plain String assignment — NOT a @Published write.
            viewModel.editorDidChange(textView.text ?? "")
            scheduleWordCount()
            // Live syntax colouring while typing (debounced).
            scheduleHighlight()
            // Single choke point for every edit path — follow the caret
            // explicitly (StableTextView blocks implicit auto-scroll).
            (textView as? StableTextView)?.revealCaret()
        }

        // MARK: Writing Tools (iOS 18+)

        @available(iOS 18.0, *)
        func textViewWritingToolsWillBegin(_ textView: UITextView) {
            highlightTimer?.invalidate()
            wordCountTimer?.invalidate()
            highlightGeneration &+= 1
        }

        @available(iOS 18.0, *)
        func textViewWritingToolsDidEnd(_ textView: UITextView) {
            viewModel.editorDidChange(textView.text ?? "")
            viewModel.updateWordCount()
            scheduleHighlight()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            // O(log lines) — cheap enough for every drag tick.
            container?.gutter.currentLine = lineIndex.line(containing: textView.selectedRange.location)

            // Fires on EVERY tick of a selection-handle drag. Do no work here
            // beyond rescheduling: no substring extraction, no word counting,
            // no SwiftUI publish. The stats are computed once the selection
            // settles.
            selectionTimer?.invalidate()
            guard textView.selectedRange.length > 0 else {
                selectionGeneration &+= 1
                Task { @MainActor [weak self] in self?.viewModel.stats.setSelection(nil) }
                return
            }
            selectionTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.publishSelection(of: textView)
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if viewModel.smartEditing,
               !BracketPairing.process(textView: textView, shouldChangeTextIn: range, replacementText: text) {
                return false
            }
            return SmartListProcessor.process(textView: textView, shouldChangeTextIn: range, replacementText: text,
                                              autoIndent: viewModel.smartEditing)
        }

        // Gutter follows vertical scrolling.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let y = scrollView.contentOffset.y
            guard y != lastGutterOffsetY else { return }
            lastGutterOffsetY = y
            container?.gutter.setNeedsDisplay()
        }

        // Large documents: re-highlight the new viewport once scrolling stops.
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            refreshViewportHighlights()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { refreshViewportHighlights() }
        }

        // MARK: Scheduling

        private func scheduleWordCount() {
            wordCountTimer?.invalidate()
            wordCountTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in self.viewModel.updateWordCount() }
            }
        }

        /// `research`: when the find bar is active, re-run the search (matches
        /// shift as the text changes) instead of only repainting.
        private func scheduleHighlight(delay: TimeInterval = 0.3, research: Bool = true) {
            highlightTimer?.invalidate()
            highlightTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    if research, self.viewModel.isSearchVisible, !self.viewModel.searchQuery.isEmpty {
                        // No scroll: the user is typing, don't yank the view.
                        self.viewModel.performSearch(scroll: false)
                    } else {
                        self.applyHighlights()
                    }
                }
            }
        }

        /// Cheap no-op for small documents.
        func refreshViewportHighlights() {
            guard let tv = container?.textView,
                  tv.textStorage.length > Self.fullHighlightLimit else { return }
            scheduleHighlight(delay: 0.08, research: false)
        }

        func cancelPendingHighlight() {
            highlightTimer?.invalidate()
            highlightGeneration &+= 1
        }

        // MARK: Selection stats

        private func publishSelection(of tv: UITextView) {
            let range = tv.selectedRange
            guard range.length > 0, NSMaxRange(range) <= tv.textStorage.length else {
                Task { @MainActor [weak self] in self?.viewModel.stats.setSelection(nil) }
                return
            }
            // O(selection), not O(document) — `tv.text` would copy everything.
            let selected = tv.textStorage.attributedSubstring(from: range).string
            selectionGeneration &+= 1
            let generation = selectionGeneration

            if range.length <= 20_000 {
                let words = TextMetrics.words(in: selected)
                let chars = selected.count
                Task { @MainActor [weak self] in
                    self?.viewModel.stats.setSelection(.init(words: words, chars: chars))
                }
                return
            }
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .utility) {
                    (TextMetrics.words(in: selected), selected.count)
                }.value
                guard let self, generation == self.selectionGeneration else { return }
                self.viewModel.stats.setSelection(.init(words: result.0, chars: result.1))
            }
        }

        // MARK: Syntax + Search Highlighting

        /// Character range to highlight: the whole document when small,
        /// otherwise the viewport plus a generous margin.
        private func highlightWindow(for tv: UITextView, total: Int) -> NSRange {
            guard total > Self.fullHighlightLimit else {
                return NSRange(location: 0, length: total)
            }
            guard tv.bounds.height > 0 else {
                return NSRange(location: 0, length: min(total, Self.highlightMargin * 2))
            }
            let lm = tv.layoutManager
            let origin = CGPoint(x: tv.contentOffset.x - tv.textContainerInset.left,
                                 y: tv.contentOffset.y - tv.textContainerInset.top)
            let rect   = CGRect(origin: origin, size: tv.bounds.size)
            let glyphs = lm.glyphRange(forBoundingRect: rect, in: tv.textContainer)
            let chars  = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let lo = max(0, chars.location - Self.highlightMargin)
            let hi = min(total, NSMaxRange(chars) + Self.highlightMargin)
            return NSRange(location: lo, length: max(0, hi - lo))
        }

        func applyHighlights() {
            guard let tv = container?.textView else { return }
            let total = tv.textStorage.length
            highlightGeneration &+= 1
            let generation = highlightGeneration

            guard total > 0 else { lastHighlightedRange = NSRange(location: 0, length: 0); return }

            let text              = tv.text ?? ""
            let rules             = viewModel.syntaxRules
            let searchMatches     = viewModel.searchMatches
            let currentMatchIndex = viewModel.currentMatchIndex
            let matchColor        = EditorTheme.searchMatch
            let activeColor       = EditorTheme.searchActive
            let rawWindow         = highlightWindow(for: tv, total: total)

            // Regex matching is read-only over an immutable String → background.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let window = (text as NSString).lineRange(for: rawWindow)

                var syntaxRanges: [(NSRange, UIColor)] = []
                for (regex, color, groups) in rules {
                    regex.enumerateMatches(in: text, options: [], range: window) { match, _, _ in
                        guard let match else { return }
                        if let color { syntaxRanges.append((match.range, color)) }
                        for (group, groupColor) in groups {
                            let r = match.range(at: group)
                            if r.location != NSNotFound, r.length > 0 { syntaxRanges.append((r, groupColor)) }
                        }
                    }
                }
                var searchRanges: [(NSRange, UIColor)] = []
                for (i, r) in searchMatches.enumerated()
                where r.location >= window.location && NSMaxRange(r) <= NSMaxRange(window) {
                    searchRanges.append((r, i == currentMatchIndex ? activeColor : matchColor))
                }

                DispatchQueue.main.async {
                    guard let self,
                          generation == self.highlightGeneration,
                          let tv = self.container?.textView,
                          tv.textStorage.length == total else { return }

                    // Never restyle under an IME composition (CJK etc.).
                    if tv.markedTextRange != nil {
                        self.scheduleHighlight(delay: 0.3, research: false)
                        return
                    }

                    // UIKit's NSLayoutManager has no temporary-attribute API, so the
                    // highlight is written into textStorage as attribute-only edits
                    // (colors only: characters, font, selection and the undo stack
                    // are untouched). Only the highlight window plus the previously
                    // highlighted range is reset/rewritten — never the whole document.
                    let storage = tv.textStorage
                    let resetRange = NSUnionRange(window, self.lastHighlightedRange)
                    let reset = NSIntersectionRange(resetRange, NSRange(location: 0, length: total))
                    let savedOffset    = tv.contentOffset
                    let savedSelection = tv.selectedRange

                    storage.beginEditing()
                    storage.addAttribute(.foregroundColor, value: EditorTheme.text, range: reset)
                    storage.removeAttribute(.backgroundColor, range: reset)
                    for (r, c) in syntaxRanges where NSMaxRange(r) <= total {
                        storage.addAttribute(.foregroundColor, value: c, range: r)
                    }
                    for (r, c) in searchRanges where NSMaxRange(r) <= total {
                        storage.addAttribute(.backgroundColor, value: c, range: r)
                    }
                    storage.endEditing()

                    if tv.selectedRange != savedSelection { tv.selectedRange = savedSelection }
                    if tv.contentOffset != savedOffset { tv.setContentOffset(savedOffset, animated: false) }
                    // Newly typed text must not inherit a keyword/string color.
                    tv.typingAttributes[.foregroundColor] = EditorTheme.text
                    tv.typingAttributes.removeValue(forKey: .backgroundColor)
                    self.lastHighlightedRange = window
                }
            }
        }

        // MARK: Keyboard

        /// The keyboard avoidance itself is done by SwiftUI, which already
        /// shrinks this view's frame. The old code ALSO added the keyboard
        /// height to `contentInset.bottom`, double-compensating: the visible
        /// area collapsed to a sliver, so dragging a selection handle was
        /// always "at the edge" and UIKit's autoscroll ran away. We no longer
        /// touch insets; we only make sure the caret is visible once the
        /// keyboard has finished appearing (StableTextView blocks implicit
        /// scrolling).
        func registerKeyboardObservers() {
            let obs = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardDidShowNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                guard let tv = self?.container?.textView as? StableTextView,
                      tv.isFirstResponder,
                      tv.selectedRange.length == 0 else { return }
                tv.revealCaret()
            }
            keyboardObservers = [obs]
        }
    }
}
