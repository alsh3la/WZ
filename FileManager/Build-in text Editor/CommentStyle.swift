//
//  NoteEditorSyntax.swift
//  Grim
//
//  Language detection, per-language highlight rules, the line index behind the
//  line-number gutter / Go to Line, and pure line operations (move, comment).
//  Part of the note editor: NoteEditorModels.swift · NoteEditorUIKit.swift · NoteControllerView.swift · NoteEditorSyntax.swift
//

import UIKit

// MARK: - Comment Style

struct CommentStyle {
    let prefix: String
    /// Non-empty for wrap-style comments (`<!-- … -->`, `/* … */`).
    let suffix: String
}

// MARK: - Syntax Language

enum SyntaxLanguage: String, CaseIterable, Identifiable {
    case plainText, swift, javascript, python, cFamily, json, html, css, markdown, shell, yaml, sql, ini, lrc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plainText:  return "Plain Text"
        case .swift:      return "Swift"
        case .javascript: return "JavaScript / TS"
        case .python:     return "Python"
        case .cFamily:    return "C-Family"
        case .json:       return "JSON"
        case .html:       return "HTML / XML"
        case .css:        return "CSS"
        case .markdown:   return "Markdown"
        case .shell:      return "Shell"
        case .yaml:       return "YAML"
        case .sql:        return "SQL"
        case .ini:        return "INI / TOML"
        case .lrc:        return "LRC Lyrics"
        }
    }

    var commentStyle: CommentStyle {
        switch self {
        case .python, .shell, .yaml, .ini,
             .lrc:                         return CommentStyle(prefix: "#", suffix: "")   // LRC players skip `#` lines
        case .sql:                         return CommentStyle(prefix: "--", suffix: "")
        case .html, .markdown:             return CommentStyle(prefix: "<!--", suffix: "-->")
        case .css:                         return CommentStyle(prefix: "/*", suffix: "*/")
        default:                           return CommentStyle(prefix: "//", suffix: "")
        }
    }

    /// File name → extension → shebang → LRC sniff (for .txt / extensionless
    /// lyrics). Unknown files are plain text, so prose gets no keyword colouring.
    static func detect(fileURL: URL?, text: String) -> SyntaxLanguage {
        var ext = ""
        if let url = fileURL {
            if let lang = byName[url.lastPathComponent.lowercased()] { return lang }
            ext = url.pathExtension.lowercased()
            if let lang = byExtension[ext] { return lang }
        }
        if text.hasPrefix("#!") {
            let shebang = text.prefix(while: { !$0.isNewline }).lowercased()
            if shebang.contains("python") { return .python }
            if shebang.contains("node") || shebang.contains("deno") || shebang.contains("bun") { return .javascript }
            if shebang.contains("swift") { return .swift }
            if shebang.contains("sh") { return .shell }
            return .plainText
        }
        if ext.isEmpty || ext == "txt", looksLikeLRC(text) { return .lrc }
        return .plainText
    }

    /// A line starting with a time tag `[mm:ss` or a standard ID tag in the first 1 KB.
    private static func looksLikeLRC(_ text: String) -> Bool {
        String(text.prefix(1024)).range(
            of: #"(?m)^[ \t]*\[(?:\d{1,3}:\d{2}|(?:ar|ti|al|au|by|length|offset|re|ve|la):)"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let byName: [String: SyntaxLanguage] = [
        "dockerfile": .shell, "makefile": .shell, "gnumakefile": .shell,
        ".bashrc": .shell, ".bash_profile": .shell, ".zshrc": .shell, ".zprofile": .shell, ".profile": .shell,
        ".gitignore": .shell, ".dockerignore": .shell,
        ".env": .ini, ".gitconfig": .ini, ".editorconfig": .ini, ".npmrc": .ini,
    ]

    private static let byExtension: [String: SyntaxLanguage] = {
        let table: [(SyntaxLanguage, String)] = [
            (.swift,      "swift"),
            (.javascript, "js mjs cjs jsx ts tsx mts cts"),
            (.python,     "py pyw pyi"),
            (.cFamily,    "c h cc cpp cxx hpp hh hxx m mm java kt kts cs go rs dart scala groovy gradle php zig"),
            (.json,       "json jsonc json5 geojson webmanifest"),
            (.html,       "html htm xhtml xml plist svg xib storyboard xsd xsl rss atom"),
            (.css,        "css scss sass less"),
            (.markdown,   "md markdown mdown mkd"),
            (.shell,      "sh bash zsh fish ksh command"),
            (.yaml,       "yml yaml"),
            (.sql,        "sql"),
            (.ini,        "ini cfg conf toml properties env"),
            (.lrc,        "lrc elrc lrcx"),
        ]
        var map: [String: SyntaxLanguage] = [:]
        for (lang, exts) in table {
            for ext in exts.split(separator: " ") { map[String(ext)] = lang }
        }
        return map
    }()
}

// MARK: - Syntax Rules

/// (regex, whole-match colour, capture-group colours). Rules apply in order —
/// later rules paint over earlier ones. A plain tuple of Foundation/UIKit
/// types so the highlighter can hand it to a background queue.
typealias SyntaxRule = (regex: NSRegularExpression, color: UIColor?, groups: [(Int, UIColor)])

@MainActor
enum SyntaxRules {
    private static var cache: [SyntaxLanguage: [SyntaxRule]] = [:]

    static func rules(for language: SyntaxLanguage) -> [SyntaxRule] {
        if let hit = cache[language] { return hit }
        let built = build(language)
        cache[language] = built
        return built
    }

    // MARK: Building blocks

    private typealias T = EditorTheme

    private static func re(_ pattern: String, _ options: NSRegularExpression.Options) -> NSRegularExpression {
        // Every pattern below is a literal: a failure is a programmer error.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func paint(_ pattern: String, _ color: UIColor,
                              _ options: NSRegularExpression.Options = []) -> SyntaxRule {
        (re(pattern, options), color, [])
    }

    private static func capture(_ pattern: String, _ groups: [(Int, UIColor)],
                                _ options: NSRegularExpression.Options = []) -> SyntaxRule {
        (re(pattern, options), nil, groups)
    }

    private static func words(_ list: String, _ color: UIColor, caseInsensitive: Bool = false) -> SyntaxRule {
        let alternation = list.split(separator: " ").joined(separator: "|")
        return paint("\\b(?:\(alternation))\\b", color, caseInsensitive ? [.caseInsensitive] : [])
    }

    /// Comments and strings in ONE leftmost-first alternation (group 1 =
    /// comment, group 2 = string), so `"http://x"` stays a string and
    /// `// "quoted"` stays a comment. Inner patterns must not capture.
    private static func tokens(comments: [String], strings: [String]) -> SyntaxRule {
        let never = #"[^\s\S]"#
        let c = comments.isEmpty ? never : comments.joined(separator: "|")
        let s = strings.isEmpty  ? never : strings.joined(separator: "|")
        return capture("(\(c))|(\(s))", [(1, T.comment), (2, T.string)])
    }

    // MARK: Shared patterns

    private static let number       = #"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?[uUlLfFdD]{0,3})\b"#
    private static let call         = #"\b([A-Za-z_][A-Za-z0-9_]*)\s*(?=\()"#
    private static let typeName     = #"\b[A-Z][A-Za-z0-9_]*\b"#
    private static let lineComment  = #"//.*"#
    private static let blockComment = #"/\*[\s\S]*?(?:\*/|\z)"#
    private static let hashComment  = #"#.*"#
    private static let spacedHash   = #"(?<![^\s])#.*"#                 // `#` at line start or after whitespace
    private static let dq           = #""(?:[^"\\\n]|\\.)*""#
    private static let dqMulti      = #""(?:[^"\\]|\\.)*""#
    private static let sq           = #"'(?:[^'\\\n]|\\.)*'"#
    private static let charLiteral  = #"'(?:\\.[^'\n]{0,8}|[^'\\\n])'"#  // not Rust lifetimes
    private static let backtick     = #"`(?:[^`\\]|\\.)*`"#
    private static let tripleDQ     = #""{3}[\s\S]*?(?:"{3}|\z)"#
    private static let pyTriple     = #"(?:\b[rRbBuUfF]{1,2})?(?:"{3}[\s\S]*?(?:"{3}|\z)|'{3}[\s\S]*?(?:'{3}|\z))"#
    private static let pyString     = #"(?:\b[rRbBuUfF]{1,2})?(?:"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')"#

    // MARK: Keywords

    private static let swiftKeywords = "actor any as associatedtype async await break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is isolated lazy let macro mutating nil nonisolated nonmutating open operator optional override package precedencegroup private protocol public repeat required rethrows return self Self sending some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet"

    private static let jsKeywords = "abstract any as async await boolean break case catch class const constructor continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface is keyof let namespace never new null number of private protected public readonly return satisfies set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield"

    private static let pythonKeywords = "False None True and as assert async await break case class cls continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield"

    private static let cKeywords = "abstract auto bool boolean break byte case catch chan char class const constexpr continue crate default defer delete do double dyn else enum explicit extends extern false fallthrough final finally float fn for friend fun func go goto if impl implements import in inline instanceof int interface internal is let long loop match mod move mut namespace new nil noexcept null nullptr object operator override package private protected pub public range ref register return select self Self short signed sizeof static struct super switch synchronized template this throw throws trait transient true try type typedef typename union unsafe unsigned use using val var virtual void volatile when where while"

    private static let sqlKeywords = "add all alter and as asc autoincrement avg begin between blob boolean by case cast char check column commit constraint count create cross date default delete desc distinct drop else end exists foreign from full group having if in index inner insert int integer into is join key left like limit max min not null offset on or order outer pragma primary real references replace returning right rollback select set sum table text then timestamp transaction trigger union unique update values varchar view when where with"

    private static let shellKeywords = "alias break case cd continue declare do done echo elif else esac eval exec exit export false fi for function if in local printf read readonly return set shift source test then trap true unset until while"

    // MARK: Per-language rules

    private static func build(_ language: SyntaxLanguage) -> [SyntaxRule] {
        switch language {
        case .plainText:
            return []

        case .swift:
            return [
                capture(call, [(1, T.function)]),
                paint(typeName, T.typeName),
                words(swiftKeywords, T.keyword),
                paint(number, T.number),
                paint(#"[@#][A-Za-z_][A-Za-z0-9_]*"#, T.attribute),
                tokens(comments: [lineComment, blockComment], strings: [tripleDQ, dq]),
            ]

        case .javascript:
            return [
                capture(call, [(1, T.function)]),
                paint(typeName, T.typeName),
                words(jsKeywords, T.keyword),
                paint(number, T.number),
                paint(#"@[A-Za-z_][A-Za-z0-9_]*"#, T.attribute),
                tokens(comments: [lineComment, blockComment], strings: [backtick, dq, sq]),
            ]

        case .python:
            return [
                capture(call, [(1, T.function)]),
                capture(#"\b(?:def|class)\s+([A-Za-z_][A-Za-z0-9_]*)"#, [(1, T.function)]),
                paint(typeName, T.typeName),
                words(pythonKeywords, T.keyword),
                paint(number, T.number),
                paint(#"^\s*@[A-Za-z_][\w.]*"#, T.attribute, [.anchorsMatchLines]),
                tokens(comments: [hashComment], strings: [pyTriple, pyString]),
            ]

        case .cFamily:
            return [
                capture(call, [(1, T.function)]),
                paint(typeName, T.typeName),
                words(cKeywords, T.keyword),
                paint(number, T.number),
                paint(#"^\s*#\s*[A-Za-z]+"#, T.attribute, [.anchorsMatchLines]),
                capture(#"^\s*#\s*(?:include|import)\s*(<[^>\n]*>)"#, [(1, T.string)], [.anchorsMatchLines]),
                paint(#"@[A-Za-z_][A-Za-z0-9_]*"#, T.attribute),
                tokens(comments: [lineComment, blockComment], strings: [tripleDQ, dq, charLiteral, backtick]),
            ]

        case .json:
            return [
                paint(number, T.number),
                words("true false null", T.keyword),
                tokens(comments: [lineComment, blockComment], strings: [dq]),
                capture(#"("(?:[^"\\\n]|\\.)*")\s*:"#, [(1, T.key)]),
            ]

        case .html:
            return [
                paint(#"&(?:[A-Za-z][A-Za-z0-9]*|#\d+|#[xX][0-9a-fA-F]+);"#, T.number),
                paint(#"</?|/?>"#, T.punctuation),
                capture(#"</?([A-Za-z][\w:.-]*)"#, [(1, T.keyword)]),
                capture(#"\s([A-Za-z_:@][\w:.-]*)(?=\s*=)"#, [(1, T.key)]),
                capture(#"=\s*("[^"]*"|'[^']*')"#, [(1, T.string)]),
                paint(#"<\?[\s\S]*?\?>|<!(?i:doctype)[^>]*>"#, T.attribute),
                paint(#"<!\[CDATA\[[\s\S]*?(?:\]\]>|\z)"#, T.string),
                paint(#"<!--[\s\S]*?(?:-->|\z)"#, T.comment),
            ]

        case .css:
            return [
                paint(#"(?<![\w#.-])-?(?:\d+\.?\d*|\.\d+)(?:px|em|rem|vh|vw|vmin|vmax|ms|s|deg|fr|pt|ch|ex|%)?(?![\w-])"#, T.number),
                paint(#"#[0-9a-fA-F]{3,8}\b"#, T.number),
                paint(#"[.#][A-Za-z_][\w-]*(?=[^{};]*\{)"#, T.typeName),
                capture(#"\b([A-Za-z-][\w-]*)\s*(?=\()"#, [(1, T.function)]),
                capture(#"(?<![\w-])(-{0,2}[A-Za-z][\w-]*)\s*(?=:[^;{}]*[;}])"#, [(1, T.key)]),
                paint(#"@[\w-]+"#, T.keyword),
                paint(#"!important\b"#, T.keyword),
                tokens(comments: [blockComment], strings: [dq, sq]),
            ]

        case .markdown:
            return [
                paint(#"^\s*(?:[-*+]|\d+[.)])(?=\s)"#, T.keyword, [.anchorsMatchLines]),
                paint(#"\[[ xX]\]"#, T.attribute),
                paint(#"<https?://[^>\s]+>|https?://[^\s)>\]]+"#, T.function),
                capture(#"!?\[([^\]\n]*)\]\(([^)\n]*)\)"#, [(1, T.function), (2, T.comment)]),
                paint(#"(?<![*\w])\*(?!\s)[^*\n]+\*(?![*\w])|(?<![_\w])_(?!\s)[^_\n]+_(?![_\w])"#, T.typeName),
                paint(#"\*\*[^*\n]+\*\*|__[^_\n]+__"#, T.attribute),
                paint(#"~~[^~\n]+~~"#, T.comment),
                paint(#"^\s{0,3}>.*$"#, T.comment, [.anchorsMatchLines]),
                paint(#"^\s{0,3}(?:-{3,}|\*{3,}|_{3,})\s*$"#, T.punctuation, [.anchorsMatchLines]),
                paint(#"^\s{0,3}#{1,6}(?:\s.*)?$"#, T.heading, [.anchorsMatchLines]),
                paint(#"`[^`\n]+`"#, T.string),
                paint(#"^\s{0,3}(?:```|~~~)[\s\S]*?(?:^\s{0,3}(?:```|~~~)[ \t]*$|\z)"#, T.string, [.anchorsMatchLines]),
                paint(#"<!--[\s\S]*?(?:-->|\z)"#, T.comment),
            ]

        case .shell:
            return [
                capture(#"^\s*(?:function\s+)?([A-Za-z_][\w-]*)\s*\(\)"#, [(1, T.function)], [.anchorsMatchLines]),
                words(shellKeywords, T.keyword),
                paint(number, T.number),
                paint(#"(?<![\w-])--?[A-Za-z][\w-]*"#, T.typeName),
                paint(#"\$(?:\{[^}\n]*\}|[A-Za-z_][A-Za-z0-9_]*|[0-9@#?*$!-])"#, T.attribute),
                tokens(comments: [spacedHash], strings: [dqMulti, #"'[^']*'"#]),
            ]

        case .yaml:
            return [
                paint(number, T.number),
                paint(#"(?<![\w.-])(?:true|false|yes|no|on|off|null)(?![\w.-])|(?<!\S)~(?!\S)"#, T.keyword, [.caseInsensitive]),
                paint(#"(?<!\S)[&*][A-Za-z0-9_-]+"#, T.attribute),
                paint(#"(?<!\S)!{1,2}[\w/:.-]*"#, T.attribute),
                paint(#"^\s*-(?=\s|$)"#, T.punctuation, [.anchorsMatchLines]),
                paint(#"^(?:---|\.\.\.)[ \t]*$"#, T.punctuation, [.anchorsMatchLines]),
                tokens(comments: [spacedHash], strings: [dq, #"'(?:[^'\n]|'')*'"#]),
                capture(#"^[ \t]*(?:-[ \t]+)?([^\s#'"\-][^:#\n]*?|"[^"\n]*"|'[^'\n]*')[ \t]*:(?=\s|$)"#,
                        [(1, T.key)], [.anchorsMatchLines]),
            ]

        case .sql:
            return [
                capture(call, [(1, T.function)]),
                words(sqlKeywords, T.keyword, caseInsensitive: true),
                paint(number, T.number),
                paint(#"(?<![:\w])[@:$][A-Za-z_][A-Za-z0-9_]*"#, T.attribute),
                paint(#""(?:[^"\n]|"")*"|`[^`\n]*`|\[[^\]\n]*\]"#, T.typeName),
                tokens(comments: [#"--.*"#, blockComment], strings: [#"'(?:[^']|'')*'"#]),
            ]

        case .ini:
            return [
                paint(number, T.number),
                words("true false yes no on off null none", T.keyword, caseInsensitive: true),
                paint(#"^\s*\[[^\]\n]*\]"#, T.keyword, [.anchorsMatchLines]),
                capture(#"^\s*([^=:#;\s\[][^=:\n]*?)\s*(?=[=:])"#, [(1, T.key)], [.anchorsMatchLines]),
                paint(#"\$\{[^}\n]*\}|%\([^)\n]*\)s"#, T.attribute),
                paint(dq, T.string),
                paint(sq, T.string),
                paint(#"^\s*[#;].*"#, T.comment, [.anchorsMatchLines]),
            ]

        case .lrc:
            // [mm:ss.xx] line tags (also [mm:ss:xx], [mm:ss], several per line),
            // <mm:ss.xx> enhanced word tags, [ar:]/[ti:]/[offset:] ID tags,
            // v1:/F:/M:/D: duet markers, (backing vocals), `#` / [#:] comments.
            return [
                paint(#"\([^)\n]*\)"#, T.comment),                                       // (backing vocals)
                paint(#"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#, T.punctuation),             // word timestamps, dimmed
                paint(#"\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]"#, T.attribute),             // line timestamps
                paint(#"(?<=\])[ \t]*(?:v\d+|bg|[FMD]):"#, T.keyword),                   // duet / voice markers
                capture(#"^[ \t]*\[([A-Za-z]+):([^\]\n]*)\]"#,
                        [(1, T.key), (2, T.string)], [.anchorsMatchLines]),               // [ar:Artist]
                paint(#"(?<=\[offset:)[ \t]*[+-]?\d+"#, T.number, [.caseInsensitive]),   // [offset:+250]
                paint(#"^[ \t]*(?:\[#:[^\]\n]*\]|#.*)"#, T.comment, [.anchorsMatchLines]),
            ]
        }
    }
}

// MARK: - Line Index

/// UTF-16 offset of every line start, kept in sync incrementally from
/// NSTextStorage edits — the gutter never rescans the document per keystroke.
/// Terminators match NSString.lineRange: \n, \r\n, \r, U+2028, U+2029, U+0085.
final class LineIndex {
    private(set) var starts: [Int] = [0]

    var lineCount: Int { starts.count }

    func rebuild(_ ns: NSString) {
        var fresh = [0]
        Self.collectStarts(in: ns, from: 1, through: ns.length, into: &fresh)
        starts = fresh
    }

    /// `editedRange` is in post-edit coordinates; `delta` is `changeInLength`.
    func apply(editedRange: NSRange, delta: Int, in ns: NSString) {
        let a      = editedRange.location
        let newEnd = NSMaxRange(editedRange)
        let oldEnd = newEnd - delta
        guard a >= 0, newEnd <= ns.length, oldEnd >= a else { rebuild(ns); return }

        // A start at p depends on chars p-1 and p, so old starts in [a, oldEnd]
        // are re-derived; everything after shifts by `delta`. Index 0 is fixed.
        let lo = lowerBound(max(1, a))
        let hi = max(lo, upperBound(oldEnd))
        var fresh: [Int] = []
        Self.collectStarts(in: ns, from: max(1, a), through: newEnd, into: &fresh)
        starts.replaceSubrange(lo..<hi, with: fresh)
        if delta != 0 {
            var i = lo + fresh.count
            while i < starts.count { starts[i] += delta; i += 1 }
        }
    }

    /// 0-based line containing `location`.
    func line(containing location: Int) -> Int {
        max(0, upperBound(location) - 1)
    }

    func isLineStart(_ location: Int) -> Bool {
        let i = lowerBound(location)
        return i < starts.count && starts[i] == location
    }

    /// First index whose start is >= value.
    private func lowerBound(_ value: Int) -> Int {
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// First index whose start is > value.
    private func upperBound(_ value: Int) -> Int {
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Appends every line start p with first <= p <= last. Chunked
    /// `getCharacters` — no per-character bridging.
    private static func collectStarts(in ns: NSString, from first: Int, through last: Int, into out: inout [Int]) {
        let length = ns.length
        let upper  = min(last, length)
        guard first >= 1, first <= upper else { return }

        let readStart = first - 1
        let readEnd   = min(upper + 1, length)          // exclusive; +1 to see "\r|\n"
        let chunkSize = 4096
        var buffer    = [unichar](repeating: 0, count: chunkSize)
        var pendingCR = -1                               // start after a \r, unless \n follows
        var pos = readStart

        while pos < readEnd {
            let n = min(chunkSize, readEnd - pos)
            let location = pos
            buffer.withUnsafeMutableBufferPointer { ptr in
                ns.getCharacters(ptr.baseAddress!, range: NSRange(location: location, length: n))
            }
            for k in 0..<n {
                let c = buffer[k]
                if pendingCR >= 0 {
                    if c != 0x0A, pendingCR >= first, pendingCR <= upper { out.append(pendingCR) }
                    pendingCR = -1
                }
                let p = location + k + 1
                switch c {
                case 0x0A, 0x2028, 0x2029, 0x85:
                    if p >= first, p <= upper { out.append(p) }
                case 0x0D:
                    pendingCR = p
                default:
                    break
                }
            }
            pos += n
        }
        if pendingCR >= 0, pendingCR == length, pendingCR >= first, pendingCR <= upper {
            out.append(pendingCR)
        }
    }
}

// MARK: - Line Operations

/// Pure functions over an NSString + selection. Each returns the range to
/// replace, its replacement and the new selection, for ONE undoable edit.
enum LineOps {
    typealias Edit = (range: NSRange, text: String, selection: NSRange)

    /// Whole lines touched by `sel`. A selection ending at column 0 does not
    /// drag in the line below (matches Xcode / VS Code).
    static func lineBlock(_ ns: NSString, _ sel: NSRange) -> NSRange {
        var r = sel
        if r.length > 0, NSMaxRange(r) <= ns.length {
            let last = ns.character(at: NSMaxRange(r) - 1)
            if last == 0x0A || last == 0x0D { r.length -= 1 }
        }
        return ns.lineRange(for: r)
    }

    /// Splits off a trailing \r\n / \n / \r / U+2028 / U+2029 / U+0085.
    /// NSString-based: Swift treats "\r\n" as ONE Character.
    static func splitTerminator(_ s: String) -> (body: String, term: String) {
        let ns = s as NSString
        let n = ns.length
        guard n > 0 else { return ("", "") }
        let last = ns.character(at: n - 1)
        if last == 0x0A {
            if n >= 2, ns.character(at: n - 2) == 0x0D { return (ns.substring(to: n - 2), "\r\n") }
            return (ns.substring(to: n - 1), "\n")
        }
        if last == 0x0D || last == 0x2028 || last == 0x2029 || last == 0x85 {
            return (ns.substring(to: n - 1), ns.substring(from: n - 1))
        }
        return (s, "")
    }

    /// Splits on "\n" (UTF-16), keeping any "\r" on the line. Same shape as
    /// components(separatedBy: "\n"), independent of grapheme handling.
    static func splitLines(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var start = 0
        while true {
            let r = ns.range(of: "\n", options: .literal,
                             range: NSRange(location: start, length: ns.length - start))
            if r.location == NSNotFound { out.append(ns.substring(from: start)); break }
            out.append(ns.substring(with: NSRange(location: start, length: r.location - start)))
            start = NSMaxRange(r)
        }
        return out
    }

    static func splitCR(_ line: String) -> (text: String, cr: String) {
        let ns = line as NSString
        if ns.length > 0, ns.character(at: ns.length - 1) == 0x0D {
            return (ns.substring(to: ns.length - 1), "\r")
        }
        return (line, "")
    }

    static func dropCR(_ line: String) -> String { splitCR(line).text }

    /// Leading spaces/tabs, in UTF-16 units.
    static func indentLength(_ s: NSString) -> Int {
        var i = 0
        while i < s.length {
            let c = s.character(at: i)
            if c == 0x20 || c == 0x09 { i += 1 } else { break }
        }
        return i
    }

    static func trimTrailingBlanks(_ s: String) -> String {
        var t = Substring(s)
        while let c = t.last, c == " " || c == "\t" || c == "\u{00A0}" || c == "\u{3000}" {
            t = t.dropLast()
        }
        return String(t)
    }

    // MARK: Move line(s)

    static func moveLines(_ ns: NSString, _ sel: NSRange, up: Bool) -> Edit? {
        let block = lineBlock(ns, sel)
        if up {
            guard block.location > 0 else { return nil }
            let prev = ns.lineRange(for: NSRange(location: block.location - 1, length: 0))
            let (pBody, pTerm) = splitTerminator(ns.substring(with: prev))
            let (bBody, bTerm) = splitTerminator(ns.substring(with: block))
            return (NSUnionRange(prev, block),
                    bBody + pTerm + pBody + bTerm,
                    NSRange(location: sel.location - prev.length, length: sel.length))
        } else {
            guard NSMaxRange(block) < ns.length else { return nil }
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
            let (bBody, bTerm) = splitTerminator(ns.substring(with: block))
            let (nBody, nTerm) = splitTerminator(ns.substring(with: next))
            let shift = (nBody as NSString).length + (bTerm as NSString).length
            return (NSUnionRange(block, next),
                    nBody + bTerm + bBody + nTerm,
                    NSRange(location: sel.location + shift, length: sel.length))
        }
    }

    // MARK: Toggle comment

    /// VS Code semantics: if every non-blank line is commented, uncomment;
    /// otherwise comment all at the block's minimum indent. Blank lines untouched.
    static func toggleComment(_ ns: NSString, _ sel: NSRange, style: CommentStyle) -> Edit? {
        guard ns.length > 0 else { return nil }
        let range = lineBlock(ns, sel)
        let (body, term) = splitTerminator(ns.substring(with: range))
        var lines = splitLines(body).map(splitCR)
        let content = lines.indices.filter {
            !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !content.isEmpty else { return nil }

        let prefix = style.prefix
        let suffix = style.suffix
        let prefixLength = (prefix as NSString).length

        let allCommented = content.allSatisfy { i in
            let s = lines[i].text as NSString
            let rest = s.substring(from: indentLength(s))
            return rest.hasPrefix(prefix) && (suffix.isEmpty || trimTrailingBlanks(rest).hasSuffix(suffix))
        }

        if allCommented {
            for i in content {
                let s = lines[i].text as NSString
                let indent = indentLength(s)
                var rest = s.substring(from: indent + prefixLength)
                if rest.hasPrefix(" ") { rest.removeFirst() }
                if !suffix.isEmpty {
                    rest = trimTrailingBlanks(rest)
                    if rest.hasSuffix(suffix) { rest.removeLast(suffix.count) }
                    if rest.hasSuffix(" ") { rest.removeLast() }
                }
                lines[i].text = s.substring(to: indent) + rest
            }
        } else {
            let column = content.map { indentLength(lines[$0].text as NSString) }.min() ?? 0
            for i in content {
                let s = lines[i].text as NSString
                var out = s.substring(to: column) + prefix + " " + s.substring(from: column)
                if !suffix.isEmpty { out = trimTrailingBlanks(out) + " " + suffix }
                lines[i].text = out
            }
        }

        let newBody = lines.map { $0.text + $0.cr }.joined(separator: "\n")
        let bodyLength = (newBody as NSString).length
        let selection: NSRange
        if sel.length > 0 {
            selection = NSRange(location: range.location, length: bodyLength)
        } else {
            let delta = bodyLength - (body as NSString).length
            let location = min(max(range.location, sel.location + delta), range.location + bodyLength)
            selection = NSRange(location: location, length: 0)
        }
        return (range, newBody + term, selection)
    }
}
