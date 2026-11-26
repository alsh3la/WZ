//
//  RSCodSmartImport.swift
//  Grim
//
//  Smart Paste Import for RS COD lists.
//
//  • Paste / type / scan (Live Text) / open a text file: bullets, numbers, checklists,
//    notes, Markdown, TaskPaper, plain lines, one long comma line, Arabic or English.
//  • Smart line-end engine: joins wrapped lines (lowercase start, hyphen break, open
//    bracket, trailing connector, hard-wrapped text), splits inline "•" bullets and
//    "1) 2) 3)" runs, blank lines always end an item.
//  • Headers → categories (# Title, Title:, **Title**, === Title ===, [Title], ALL CAPS,
//    a line followed by bullets). Done marks ([x] ☑ ✅ ✓ ~~text~~ (done)). Duplicates.
//  • Advanced Mode: Name ↔ Value / Note split with live colour highlighting in the editor
//    (":", "=", " - ", "→", "|", tab, "....", "(…)", "7", "x2", "2x", "$4.99", "On",
//    "// note", "!!!" → High, indented lines under an item → note).
//  • Preview: tap to edit, long-press (swap / merge / join / move / exclude / delete),
//    swipe to exclude or delete, bulk actions, copy cleaned list.
//  • Import as New List or Merge into a list (Skip / Update / Keep Both for existing items).
//  • Draft autosave, persisted options, one-step "Undo Last Import".
//
//  Integration (Rscod.swift) — 2 lines:
//    1. `private func updateListPill()`  →  `func updateListPill()`
//    2. viewDidLoad(), right after `setupSync()`:  `installSmartImportButton()`
//

import UIKit
import NaturalLanguage
import UniformTypeIdentifiers

// MARK: - Options

enum RSImportSplitMode: Int, Codable, CaseIterable {
    case smart, lines, sentences, commas

    var title: String {
        switch self {
        case .smart:     return "Smart"
        case .lines:     return "Every Line"
        case .sentences: return "Sentences"
        case .commas:    return "Commas"
        }
    }

    var icon: String {
        switch self {
        case .smart:     return "wand.and.stars"
        case .lines:     return "list.bullet"
        case .sentences: return "text.alignleft"
        case .commas:    return "textformat.abc.dottedunderline"
        }
    }

    var hint: String {
        switch self {
        case .smart:     return "Detects where each item ends, joins wrapped lines"
        case .lines:     return "Every non-empty line is one item"
        case .sentences: return "Splits paragraphs into sentences"
        case .commas:    return "Splits on , ; ، ؛ and new lines"
        }
    }
}

struct RSImportOptions: Codable, Equatable {
    var splitMode: RSImportSplitMode = .smart
    var advanced = true
    var detectHeaders = true
    var subItemsAsNotes = true
    var trailingValues = true
    var detectChecked = true
    var removeDuplicates = true
    var capitalize = false

    private static let storeKey = "RSCod.smartImport.options"

    static func load() -> RSImportOptions {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let decoded = try? JSONDecoder().decode(RSImportOptions.self, from: data) else {
            return RSImportOptions()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
    }
}

enum RSImportDuplicatePolicy: Int, CaseIterable {
    case skip, update, keepBoth

    var title: String {
        switch self {
        case .skip:     return "Skip"
        case .update:   return "Update"
        case .keepBoth: return "Keep Both"
        }
    }

    var verb: String {
        switch self {
        case .skip:     return "skipped"
        case .update:   return "updated"
        case .keepBoth: return "added again"
        }
    }
}

// MARK: - Parse Models

struct RSImportItem {
    var id = UUID()
    var name: String
    var value: String
    var note: String
    var isChecked: Bool
    var included = true
    var isDuplicate = false
    var nameRange: NSRange? = nil

    /// What lands in `CODItem.value`: short value, then the note on following lines.
    var combinedValue: String {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return n }
        if n.isEmpty { return v }
        return v + "\n" + n
    }
}

struct RSImportSection {
    var id = UUID()
    var name: String?
    var items: [RSImportItem]
}

enum RSHighlightKind: Hashable {
    case bullet, checkbox, checked, header, name, doneName, separator, value, note, ignored, duplicate
}

struct RSHighlight {
    let range: NSRange
    let kind: RSHighlightKind
}

struct RSImportResult {
    var sections: [RSImportSection] = []
    var highlights: [RSHighlight] = []
    var ignoredCount = 0
    var sourceLength = 0

    var items: [RSImportItem] { sections.flatMap { $0.items } }
    var hasUnheaded: Bool { sections.contains { $0.name == nil } }
}

// MARK: - Text Scanner (UTF-16 / NSRange based)

fileprivate struct RSImportTextScanner {
    let ns: NSString
    let s: String

    init(_ text: String) {
        let n = NSString(string: text)
        ns = n
        s = n as String
    }

    var length: Int { ns.length }

    func char(_ i: Int) -> unichar { ns.character(at: i) }

    func sub(_ r: NSRange) -> String {
        guard r.location != NSNotFound, r.length > 0, NSMaxRange(r) <= ns.length else { return "" }
        return ns.substring(with: r)
    }

    func first(_ rx: NSRegularExpression?, _ r: NSRange) -> NSTextCheckingResult? {
        guard let rx, r.location != NSNotFound, r.length > 0, NSMaxRange(r) <= ns.length else { return nil }
        return rx.firstMatch(in: s, options: [], range: r)
    }

    func all(_ rx: NSRegularExpression?, _ r: NSRange) -> [NSTextCheckingResult] {
        guard let rx, r.location != NSNotFound, r.length > 0, NSMaxRange(r) <= ns.length else { return [] }
        return rx.matches(in: s, options: [], range: r)
    }

    func trim(_ r: NSRange) -> NSRange {
        guard r.location != NSNotFound else { return NSRange(location: 0, length: 0) }
        var a = r.location
        var b = min(NSMaxRange(r), ns.length)
        while a < b, Self.isSpace(ns.character(at: a)) { a += 1 }
        while b > a, Self.isSpace(ns.character(at: b - 1)) { b -= 1 }
        return NSRange(location: a, length: b - a)
    }

    static func isSpace(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0xA0 || c == 0x3000 || c == 0x200B || c == 0xFEFF
    }

    static func isDigit(_ c: unichar) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x660 && c <= 0x669)
    }
}

// MARK: - Patterns

fileprivate enum RSImportRx {
    static func make(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    // Line structure
    static let bullet = make(#"^(?:[-*+•◦▪▫‣⁃∙·●○■►▶➤➢→⇒✱–—>]{1,3}(?=[ \t ])|\(?(?:\d{1,3}|[٠-٩]{1,3}|[A-Za-z]|[ivxIVX]{2,4})[.)\]](?=[ \t ])|\(\d{1,3}\)(?=[ \t ]))[ \t ]*"#)
    static let checkbox = make(#"^(?:\[([ xX✓✔*\-])\]|([☐□⬜☑☒✅✔✓])\x{FE0F}?)[ \t ]*"#)
    static let separator = make(#"^(?:[-=_*~•·.][ \t]*){3,}$"#)

    // Headers
    static let mdHeading = make(#"^#{1,6}[ \t]+(.+?)[ \t#]*$"#)
    static let wrappedHeading = make(#"^(?:={2,}|-{2,}|\*{2,}|_{2,})[ \t]*([^=*_]+?)[ \t]*(?:={2,}|-{2,}|\*{2,}|_{2,}):?$"#)
    static let bracketHeading = make(#"^\[([^\[\]]{2,60})\]:?$"#)

    // Done marks
    static let strike = make(#"^~~(.+?)~~$"#)
    static let trailingCheck = make(#"[ \t]*(?:✅|✔\x{FE0F}?|✓|☑\x{FE0F}?|\((?:done|x)\)|\[(?:done|x)\])$"#, [.caseInsensitive])

    // Value / note
    static let comment = make(#"[ \t]+(//|#)[ \t]+(\S.*)$"#)
    static let priority = make(#"(?:^|[ \t]+)(!{2,3}|[!#](?:urgent|high|medium|med|low)\b|\((?:urgent|high|medium|low)(?:[ \t]+priority)?\))[ \t]*$"#, [.caseInsensitive])
    static let tab = make(#"\t+"#)
    static let pipe = make(#"[ \t]*\|[ \t]*"#)
    static let arrow = make(#"[ \t]*(?:=>|->|→|⇒|➜|➔|⟶)[ \t]*"#)
    static let colon = make(#"[ \t]*[:：][ \t]*"#)
    static let equals = make(#"[ \t]*(?<![=!<>])=(?![=>])[ \t]*"#)
    static let dash = make(#"[ \t]+[-–—]{1,2}[ \t]+"#)
    static let leader = make(#"[ \t]*(?:\.{3,}|…+|_{3,}|·{3,})[ \t]*"#)
    static let paren = make(#"[ \t]*\(([^()]{1,80})\)[ \t]*$"#)
    static let leadingQty = make(#"^(\d+[ \t]?[x×]|[x×][ \t]?\d+)[ \t]+"#, [.caseInsensitive])
    static let trailingValue = make(#"[ \t]+((?:[$€£¥][ \t]?)?(?:[x×][ \t]?)?[-+]?\d+(?:[.,:/]\d+)*(?:[ \t]?(?:%|°[cf]?|x|×|[$€£]|kg|k|mg|ml|m|g|lbs?|l|pcs?|hz|fps|ms|secs?|s|mins?|h|hrs?|days?|d|gb|mb|tb|mm|cm|km|bd|bhd|usd|sar|aed))?)$"#, [.caseInsensitive])
    static let toggle = make(#"[ \t]+(on|off|yes|no|enabled|disabled|true|false)$"#, [.caseInsensitive])

    // Splitting
    static let inlineBullet = make(#"[•◦▪‣●■►➤](?=[ \t])"#)
    static let inlineNumber = make(#"(?:^|(?<=[ \t]))(\d{1,2})[.)](?=[ \t])"#)
    static let commaSep = make(#"[ \t]*(?:(?<!\d),|,(?!\d)|[;،؛])[ \t]*"#)
}

// MARK: - Smart List Engine

enum RSSmartListEngine {

    // MARK: Public helpers

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Case / diacritic / width-insensitive identity used for duplicates & merging.
    static func key(_ s: String) -> String {
        collapse(s)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
    }

    static func isNoteLike(_ v: String) -> Bool {
        v.count > 28
            || v.contains(where: { $0.isNewline })
            || v.split(whereSeparator: { $0.isWhitespace }).count >= 5
    }

    private static let edgeTrim = CharacterSet(charactersIn: ",;:•·-–—\"'“”‘’`*_").union(.whitespacesAndNewlines)
    private static let valueTrim = CharacterSet(charactersIn: ",;\"'“”‘’`").union(.whitespacesAndNewlines)

    static func cleanName(_ s: String, capitalize: Bool) -> String {
        var t = s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
        t = collapse(t).trimmingCharacters(in: edgeTrim)
        if capitalize, let f = t.first, f.isLowercase {
            t = f.uppercased() + String(t.dropFirst())
        }
        return t
    }

    static func cleanValue(_ s: String) -> String {
        collapse(s).trimmingCharacters(in: valueTrim)
    }

    // MARK: Internal types

    private struct Segment {
        var range: NSRange
        var blankBefore: Bool
    }

    private struct RawLine {
        var range: NSRange
        var indent: Int
        var contentRange: NSRange
        var content: String
        var blankBefore: Bool
        var visualLength: Int
        var hasBullet = false
        var isNumbered = false
        var bulletRange: NSRange? = nil
        var checkRange: NSRange? = nil
        var check: Bool? = nil
        var isSeparator = false
    }

    private enum Target { case name, value, note }

    private struct Anchor {
        var sec: Int
        var idx: Int
        var indent: Int
        var prev: RawLine
        var target: Target
    }

    private enum Attach { case detached, continuation, note }

    private struct Cut {
        var name: NSRange
        var sep: NSRange?
        var value: NSRange
    }

    private struct ValueSplit {
        var nameR: NSRange
        var sepR: [NSRange] = []
        var valueR: NSRange? = nil
        var valueIsNote = false
        var noteR: [NSRange] = []
        var extraValueR: [NSRange] = []
        var value = ""
        var note = ""
    }

    private static let checkedMarks: Set<String> = ["x", "X", "✓", "✔", "*", "☑", "☒", "✅"]

    // MARK: Parse

    static func parse(_ text: String, options o: RSImportOptions) -> RSImportResult {
        var result = RSImportResult()
        let sc = RSImportTextScanner(text)
        result.sourceLength = sc.length
        guard sc.length > 0 else { return result }

        let lines = makeSegments(sc, mode: o.splitMode).compactMap { makeRawLine(sc, $0) }
        let contentLines = lines.filter { !$0.isSeparator }
        let bulleted = contentLines.filter { $0.hasBullet || $0.check != nil }.count
        let docBulleted = bulleted >= 2 && bulleted * 3 >= contentLines.count
        let smart = o.splitMode == .smart
        let wrap = smart ? wrapWidth(contentLines) : nil
        let notesOn = o.advanced && o.subItemsAsNotes

        var sections = [RSImportSection(name: nil, items: [])]
        var hl: [RSHighlight] = []
        hl.reserveCapacity(lines.count * 4)
        var ignored = 0
        var anchor: Anchor?

        for k in lines.indices {
            let line = lines[k]

            if line.isSeparator {
                hl.append(.init(range: line.range, kind: .ignored))
                ignored += 1
                anchor = nil
                continue
            }

            let next: RawLine? = k + 1 < lines.count ? lines[k + 1] : nil
            let attachable = anchor != nil && !line.blankBefore

            // 1. Header → category
            if o.detectHeaders,
               let title = headerTitle(sc, line, next: next, docBulleted: docBulleted, afterItem: attachable) {
                if let b = line.bulletRange { hl.append(.init(range: b, kind: .bullet)) }
                hl.append(.init(range: line.contentRange, kind: .header))
                sections.append(RSImportSection(name: title, items: []))
                anchor = nil
                continue
            }

            // 2. Continuation of / note for the previous item
            if attachable, var a = anchor {
                let mode = attachment(line, a, smart: smart, notesOn: notesOn, docBulleted: docBulleted, wrap: wrap)
                if mode != .detached {
                    var item = sections[a.sec].items[a.idx]
                    let text = collapse(line.content)
                    if let b = line.bulletRange { hl.append(.init(range: b, kind: .bullet)) }
                    if let c = line.checkRange {
                        hl.append(.init(range: c, kind: line.check == true ? .checked : .checkbox))
                    }
                    if mode == .note {
                        let mark = line.check == true ? "✓ " : ((line.hasBullet || line.check != nil) ? "• " : "")
                        item.note = join(item.note, mark + text, "\n")
                        hl.append(.init(range: line.contentRange, kind: .note))
                        a.target = .note
                    } else {
                        let glue = endsWithHyphenBreak(a.prev.content) ? "" : " "
                        switch a.target {
                        case .name:
                            item.name = cleanName(item.name + glue + text, capitalize: false)
                            hl.append(.init(range: line.contentRange, kind: item.isChecked ? .doneName : .name))
                        case .value:
                            item.value = cleanValue(item.value + glue + text)
                            hl.append(.init(range: line.contentRange, kind: .value))
                            if isNoteLike(item.value) {
                                item.note = join(item.value, item.note, "\n")
                                item.value = ""
                                a.target = .note
                            }
                        case .note:
                            item.note = join(item.note, text, glue)
                            hl.append(.init(range: line.contentRange, kind: .note))
                        }
                    }
                    sections[a.sec].items[a.idx] = item
                    a.prev = line
                    anchor = a
                    continue
                }
            }

            // 3. New item
            guard let built = buildItem(sc, line, o, &hl) else {
                hl.append(.init(range: line.range, kind: .ignored))
                ignored += 1
                continue
            }
            let (item, target) = built
            let s = sections.count - 1
            sections[s].items.append(item)
            anchor = Anchor(sec: s, idx: sections[s].items.count - 1, indent: line.indent, prev: line, target: target)
        }

        // Duplicates inside each section
        for s in sections.indices {
            var seen = Set<String>()
            for i in sections[s].items.indices {
                let k = key(sections[s].items[i].name)
                if seen.contains(k) {
                    sections[s].items[i].isDuplicate = true
                    if o.removeDuplicates { sections[s].items[i].included = false }
                    if let r = sections[s].items[i].nameRange { hl.append(.init(range: r, kind: .duplicate)) }
                } else {
                    seen.insert(k)
                }
            }
        }

        sections.removeAll { $0.items.isEmpty }
        result.sections = sections
        result.highlights = hl
        result.ignoredCount = ignored
        return result
    }

    // MARK: Segmenting (where does each candidate item start/end?)

    private static func physicalLines(_ sc: RSImportTextScanner) -> [NSRange] {
        var out: [NSRange] = []
        let len = sc.length
        var start = 0
        var i = 0
        while i < len {
            let c = sc.char(i)
            if c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 || c == 0x85 || c == 0x0B || c == 0x0C {
                out.append(NSRange(location: start, length: i - start))
                if c == 0x0D, i + 1 < len, sc.char(i + 1) == 0x0A { i += 1 }
                i += 1
                start = i
            } else {
                i += 1
            }
        }
        if start < len { out.append(NSRange(location: start, length: len - start)) }
        return out
    }

    private static func makeSegments(_ sc: RSImportTextScanner, mode: RSImportSplitMode) -> [Segment] {
        var base: [Segment] = []
        var blank = true
        for r in physicalLines(sc) {
            if sc.trim(r).length == 0 { blank = true; continue }
            base.append(Segment(range: r, blankBefore: blank))
            blank = false
        }

        switch mode {
        case .lines:
            return base

        case .commas:
            return base.flatMap { separatorSplit(sc, $0, RSImportRx.commaSep) }

        case .sentences:
            return sentenceSplit(sc, base)

        case .smart:
            var out: [Segment] = []
            for seg in base { out.append(contentsOf: inlineSplit(sc, seg)) }
            // One long line of comma-separated short things → items.
            if base.count == 1, out.count == 1, let only = base.first {
                let t = sc.trim(only.range)
                if sc.first(RSImportRx.colon, t) == nil {
                    let parts = separatorSplit(sc, only, RSImportRx.commaSep)
                    if parts.count >= 3, parts.allSatisfy({ wordCount(sc.sub($0.range)) <= 6 }) { return parts }
                }
            }
            return out
        }
    }

    private static func separatorSplit(_ sc: RSImportTextScanner, _ seg: Segment, _ rx: NSRegularExpression?) -> [Segment] {
        let matches = sc.all(rx, seg.range)
        guard !matches.isEmpty else { return [seg] }
        var out: [Segment] = []
        var cursor = seg.range.location
        var first = true
        func add(_ r: NSRange) {
            let t = sc.trim(r)
            guard t.length > 0 else { return }
            out.append(Segment(range: t, blankBefore: first ? seg.blankBefore : false))
            first = false
        }
        for m in matches {
            add(NSRange(location: cursor, length: m.range.location - cursor))
            cursor = NSMaxRange(m.range)
        }
        add(NSRange(location: cursor, length: NSMaxRange(seg.range) - cursor))
        return out.isEmpty ? [seg] : out
    }

    private static func inlineSplit(_ sc: RSImportTextScanner, _ seg: Segment) -> [Segment] {
        let t = sc.trim(seg.range)
        guard t.length > 3 else { return [seg] }

        var cuts: [Int] = []
        let bullets = sc.all(RSImportRx.inlineBullet, t)
        if bullets.count >= 2 {
            cuts = bullets.map { $0.range.location }.filter { $0 > t.location }
        } else {
            let nums = sc.all(RSImportRx.inlineNumber, t)
            if nums.count >= 2 {
                let values = nums.compactMap { Int(sc.sub($0.range(at: 1))) }
                if values.count == nums.count, let f = values.first, values == Array(f..<(f + values.count)) {
                    cuts = nums.map { $0.range.location }.filter { $0 > t.location }
                }
            }
        }
        guard !cuts.isEmpty else { return [seg] }

        var out: [Segment] = []
        var start = seg.range.location
        for (i, c) in (cuts + [NSMaxRange(seg.range)]).enumerated() {
            let r = NSRange(location: start, length: c - start)
            if sc.trim(r).length > 0 {
                out.append(Segment(range: r, blankBefore: i == 0 ? seg.blankBefore : false))
            }
            start = c
        }
        return out.isEmpty ? [seg] : out
    }

    private static func sentenceSplit(_ sc: RSImportTextScanner, _ base: [Segment]) -> [Segment] {
        var paras: [Segment] = []
        var lastWasBulleted = false
        for seg in base {
            let t = sc.trim(seg.range)
            let isBulleted = sc.first(RSImportRx.bullet, t) != nil || sc.first(RSImportRx.checkbox, t) != nil
            if let last = paras.last, !seg.blankBefore, !isBulleted, !lastWasBulleted {
                paras[paras.count - 1].range = NSRange(location: last.range.location,
                                                       length: NSMaxRange(seg.range) - last.range.location)
            } else {
                paras.append(seg)
            }
            lastWasBulleted = isBulleted
        }

        var out: [Segment] = []
        for p in paras {
            let str = sc.sub(p.range)
            guard !str.isEmpty else { continue }
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = str
            var first = true
            tokenizer.enumerateTokens(in: str.startIndex..<str.endIndex) { r, _ in
                let nr = NSRange(r, in: str)
                let abs = NSRange(location: p.range.location + nr.location, length: nr.length)
                if sc.trim(abs).length > 0 {
                    out.append(Segment(range: abs, blankBefore: first ? p.blankBefore : false))
                    first = false
                }
                return true
            }
            if first { out.append(p) }
        }
        return out
    }

    // MARK: Line analysis

    private static func makeRawLine(_ sc: RSImportTextScanner, _ seg: Segment) -> RawLine? {
        let start = seg.range.location
        let end = NSMaxRange(seg.range)
        var i = start
        var indent = 0
        while i < end {
            let c = sc.char(i)
            if c == 0x20 || c == 0xA0 || c == 0x3000 {
                indent += 1
            } else if c == 0x09 {
                indent += 4
            } else if c == 0x200B || c == 0xFEFF {
                // zero-width: ignore
            } else {
                break
            }
            i += 1
        }
        var e = end
        while e > i, RSImportTextScanner.isSpace(sc.char(e - 1)) { e -= 1 }
        guard e > i else { return nil }

        let trimmed = NSRange(location: i, length: e - i)
        var line = RawLine(range: trimmed, indent: indent, contentRange: trimmed, content: "",
                           blankBefore: seg.blankBefore, visualLength: indent + trimmed.length)

        if sc.first(RSImportRx.separator, trimmed) != nil {
            line.isSeparator = true
            line.content = sc.sub(trimmed)
            return line
        }

        var r = trimmed
        // "--- Title ---" must not lose its dashes to the bullet rule.
        let wrappedHeader = sc.first(RSImportRx.wrappedHeading, trimmed) != nil
        if !wrappedHeader, let m = sc.first(RSImportRx.bullet, r) {
            line.hasBullet = true
            let c0 = sc.char(m.range.location)
            line.isNumbered = RSImportTextScanner.isDigit(c0) || c0 == 0x28
                || (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
            line.bulletRange = sc.trim(m.range)
            r = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(r) - NSMaxRange(m.range))
        }
        if let m = sc.first(RSImportRx.checkbox, r) {
            let g1 = m.range(at: 1)
            let g2 = m.range(at: 2)
            let mark = g1.location != NSNotFound ? sc.sub(g1) : (g2.location != NSNotFound ? sc.sub(g2) : "")
            line.check = checkedMarks.contains(mark)
            line.checkRange = sc.trim(m.range)
            r = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(r) - NSMaxRange(m.range))
        }
        r = sc.trim(r)
        guard r.length > 0 else { return nil }   // bare bullet / checkbox
        line.contentRange = r
        line.content = sc.sub(r)
        return line
    }

    private static func wrapWidth(_ lines: [RawLine]) -> Int? {
        let lens = lines.map { $0.visualLength }
        guard lens.count >= 4 else { return nil }
        let sorted = lens.sorted()
        let p90 = sorted[Int(Double(sorted.count - 1) * 0.9)]
        guard p90 >= 35, let maxLen = sorted.last, maxLen <= p90 + 3 else { return nil }
        let long = lens.filter { $0 * 5 >= p90 * 4 }.count
        return long * 5 >= lens.count * 2 ? p90 : nil
    }

    private static func headerTitle(_ sc: RSImportTextScanner, _ line: RawLine, next: RawLine?,
                                    docBulleted: Bool, afterItem: Bool) -> String? {
        guard line.check == nil else { return nil }
        let c = line.content

        if !line.hasBullet {
            for rx in [RSImportRx.mdHeading, RSImportRx.wrappedHeading, RSImportRx.bracketHeading] {
                if let m = sc.first(rx, line.contentRange) {
                    let t = cleanName(sc.sub(m.range(at: 1)), capitalize: false)
                    if !t.isEmpty { return t }
                }
            }
        }

        if c.hasSuffix(":") || c.hasSuffix("：") {
            let t = cleanName(String(c.dropLast()), capitalize: false)
            let nextDeeper = next.map { !$0.blankBefore && $0.indent > line.indent } ?? false
            if !t.isEmpty, t.count <= 60, !t.contains(":"), (!line.hasBullet || nextDeeper) {
                return t
            }
        }

        guard !line.hasBullet else { return nil }

        if let n = next, isAllCapsTitle(c), !isAllCapsTitle(n.content) {
            return cleanName(c, capitalize: false)
        }

        // A short plain line that opens a block of bullets.
        if let n = next, !n.blankBefore,
           line.blankBefore || !afterItem,
           n.hasBullet || n.check != nil,
           docBulleted || n.indent > line.indent,
           c.count <= 50, !isTerminal(c) {
            return cleanName(c, capitalize: false)
        }
        return nil
    }

    private static func attachment(_ line: RawLine, _ a: Anchor, smart: Bool, notesOn: Bool,
                                   docBulleted: Bool, wrap: Int?) -> Attach {
        let deeper = line.indent > a.indent
        if line.hasBullet || line.check != nil {
            return (deeper && notesOn) ? .note : .detached
        }
        let pc = a.prev.content
        if smart && (endsWithHyphenBreak(pc) || hasUnbalancedOpen(pc)) { return .continuation }
        if deeper && notesOn { return .note }
        guard smart else { return .detached }
        if let w = wrap, a.prev.visualLength >= w * 3 / 4, !isTerminal(pc), startsLowercase(line.content) {
            return .continuation
        }
        if docBulleted {
            if startsLowercase(line.content) && !isTerminal(pc) { return .continuation }
            if endsWithConnector(pc) { return .continuation }
            if deeper { return .continuation }
        }
        return .detached
    }

    // MARK: Item building

    private static func buildItem(_ sc: RSImportTextScanner, _ line: RawLine, _ o: RSImportOptions,
                                  _ hl: inout [RSHighlight]) -> (RSImportItem, Target)? {
        var cR = line.contentRange
        var checked = o.detectChecked && (line.check ?? false)
        var marks: [RSHighlight] = []
        if let b = line.bulletRange { marks.append(.init(range: b, kind: .bullet)) }
        if let c = line.checkRange { marks.append(.init(range: c, kind: line.check == true ? .checked : .checkbox)) }

        if o.detectChecked {
            if let m = sc.first(RSImportRx.strike, cR) {
                let inner = m.range(at: 1)
                if inner.location != NSNotFound {
                    checked = true
                    marks.append(.init(range: NSRange(location: cR.location, length: inner.location - cR.location), kind: .checkbox))
                    marks.append(.init(range: NSRange(location: NSMaxRange(inner), length: NSMaxRange(cR) - NSMaxRange(inner)), kind: .checkbox))
                    cR = inner
                }
            }
            if let m = sc.first(RSImportRx.trailingCheck, cR), m.range.location > cR.location {
                checked = true
                marks.append(.init(range: m.range, kind: .checked))
                cR = NSRange(location: cR.location, length: m.range.location - cR.location)
            }
        }
        cR = sc.trim(cR)
        guard cR.length > 0 else { return nil }

        var nameR = cR
        var value = ""
        var note = ""
        if o.advanced {
            let sp = splitValue(sc, cR, o)
            nameR = sp.nameR
            value = sp.value
            note = sp.note
            for r in sp.sepR { marks.append(.init(range: r, kind: .separator)) }
            if let v = sp.valueR { marks.append(.init(range: v, kind: sp.valueIsNote ? .note : .value)) }
            for r in sp.noteR { marks.append(.init(range: r, kind: .note)) }
            for r in sp.extraValueR { marks.append(.init(range: r, kind: .value)) }
        }

        var name = cleanName(sc.sub(nameR), capitalize: o.capitalize)
        if name.isEmpty {
            if !value.isEmpty { name = value; value = "" }
            else if !note.isEmpty { name = note; note = "" }
            else { return nil }
        }
        marks.append(.init(range: nameR, kind: checked ? .doneName : .name))
        hl.append(contentsOf: marks)

        var item = RSImportItem(name: name, value: value, note: note, isChecked: checked)
        item.nameRange = nameR
        let target: Target = !note.isEmpty ? .note : (!value.isEmpty ? .value : .name)
        return (item, target)
    }

    private static func splitValue(_ sc: RSImportTextScanner, _ r0: NSRange, _ o: RSImportOptions) -> ValueSplit {
        var work = r0
        var out = ValueSplit(nameR: r0)
        var notes: [String] = []
        var priority: String? = nil

        // "Task // note"  or  "Task # note"
        if let m = sc.first(RSImportRx.comment, work), m.range.location > work.location {
            let nr = m.range(at: 2)
            out.sepR.append(m.range(at: 1))
            out.noteR.append(nr)
            notes.append(cleanValue(sc.sub(nr)))
            work = sc.trim(NSRange(location: work.location, length: m.range.location - work.location))
        }
        // "Task !!!"  "Task #high"  "Task (high priority)"
        if let m = sc.first(RSImportRx.priority, work), m.range.location > work.location {
            let pr = m.range(at: 1)
            priority = priorityLabel(sc.sub(pr))
            out.extraValueR.append(pr)
            work = sc.trim(NSRange(location: work.location, length: m.range.location - work.location))
        }
        out.nameR = work

        if let cut = findCut(sc, work, o) {
            out.nameR = cut.name
            if let s = cut.sep { out.sepR.append(s) }
            let v = cleanValue(sc.sub(cut.value))
            if !v.isEmpty {
                out.valueR = cut.value
                if isNoteLike(v) {
                    out.valueIsNote = true
                    notes.insert(v, at: 0)
                } else {
                    out.value = v
                }
            }
        }
        if let p = priority {
            if out.value.isEmpty { out.value = p } else { notes.append("Priority: \(p)") }
        }
        out.note = notes.filter { !$0.isEmpty }.joined(separator: "\n")
        return out
    }

    private static func findCut(_ sc: RSImportTextScanner, _ w: NSRange, _ o: RSImportOptions) -> Cut? {
        guard w.length > 1 else { return nil }
        let end = NSMaxRange(w)

        func cut(at m: NSRange) -> Cut? {
            let l = sc.trim(NSRange(location: w.location, length: m.location - w.location))
            let r = sc.trim(NSRange(location: NSMaxRange(m), length: end - NSMaxRange(m)))
            guard l.length > 0, r.length > 0 else { return nil }
            return Cut(name: l, sep: m, value: r)
        }

        // Explicit separators, strongest first
        for rx in [RSImportRx.tab, RSImportRx.pipe, RSImportRx.arrow] {
            if let m = sc.first(rx, w), let c = cut(at: m.range) { return c }
        }

        for m in sc.all(RSImportRx.colon, w) {
            var pos = NSNotFound
            for i in m.range.location..<NSMaxRange(m.range) {
                let ch = sc.char(i)
                if ch == 0x3A || ch == 0xFF1A { pos = i; break }
            }
            guard pos != NSNotFound else { continue }
            // 10:30, 16:9
            if pos > 0, pos + 1 < sc.length,
               RSImportTextScanner.isDigit(sc.char(pos - 1)), RSImportTextScanner.isDigit(sc.char(pos + 1)) { continue }
            // https://
            if pos + 2 < sc.length, sc.char(pos + 1) == 0x2F, sc.char(pos + 2) == 0x2F { continue }
            if let c = cut(at: m.range), c.name.length <= 60 { return c }
        }

        for rx in [RSImportRx.equals, RSImportRx.dash] {
            if let m = sc.first(rx, w), let c = cut(at: m.range) { return c }
        }

        if let m = sc.first(RSImportRx.leader, w), let c = cut(at: m.range), c.value.length <= 24 { return c }

        if let m = sc.first(RSImportRx.paren, w) {
            let l = sc.trim(NSRange(location: w.location, length: m.range.location - w.location))
            let v = m.range(at: 1)
            if l.length > 0, v.location != NSNotFound { return Cut(name: l, sep: nil, value: v) }
        }

        guard o.trailingValues else { return nil }

        // "2x Milk"
        if let m = sc.first(RSImportRx.leadingQty, w) {
            let rest = sc.trim(NSRange(location: NSMaxRange(m.range), length: end - NSMaxRange(m.range)))
            let v = m.range(at: 1)
            if rest.length > 0, v.location != NSNotFound { return Cut(name: rest, sep: nil, value: v) }
        }
        // "Sensitivity 7", "Milk x2", "Coffee $4.50", "Delay 250 ms"
        if let m = sc.first(RSImportRx.trailingValue, w) {
            let l = sc.trim(NSRange(location: w.location, length: m.range.location - w.location))
            let v = m.range(at: 1)
            if l.length > 0, v.location != NSNotFound, sc.sub(l).contains(where: { $0.isLetter }) {
                return Cut(name: l, sep: nil, value: v)
            }
        }
        // "Target Assist On"
        if let m = sc.first(RSImportRx.toggle, w) {
            let l = sc.trim(NSRange(location: w.location, length: m.range.location - w.location))
            let v = m.range(at: 1)
            if l.length > 0, v.location != NSNotFound, wordCount(sc.sub(l)) <= 4 {
                return Cut(name: l, sep: nil, value: v)
            }
        }
        return nil
    }

    // MARK: Small helpers

    private static func join(_ a: String, _ b: String, _ sep: String) -> String {
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + sep + b
    }

    private static func priorityLabel(_ raw: String) -> String {
        let s = raw.lowercased()
        if s.contains("low") { return "Low" }
        if s.contains("med") || s == "!!" { return "Medium" }
        return "High"
    }

    private static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).count
    }

    private static func isTerminal(_ s: String) -> Bool {
        guard let l = s.last else { return false }
        return ".!?:;…。؟".contains(l)
    }

    private static func startsLowercase(_ s: String) -> Bool {
        guard let f = s.first else { return false }
        return f.isLetter && f.isLowercase
    }

    private static func endsWithHyphenBreak(_ s: String) -> Bool {
        guard s.count >= 3, s.last == "-" else { return false }
        return s.dropLast().last?.isLetter ?? false
    }

    private static func hasUnbalancedOpen(_ s: String) -> Bool {
        var paren = 0, bracket = 0, quote = 0
        for ch in s {
            switch ch {
            case "(": paren += 1
            case ")": paren -= 1
            case "[": bracket += 1
            case "]": bracket -= 1
            case "“": quote += 1
            case "”": quote -= 1
            default: break
            }
        }
        return paren > 0 || bracket > 0 || quote > 0
    }

    private static let connectors: Set<String> = [
        "and", "or", "with", "to", "the", "a", "an", "of", "for", "from", "in", "on", "at", "by", "but",
        "و", "أو", "في", "من", "على", "مع",
    ]

    private static func endsWithConnector(_ s: String) -> Bool {
        guard let l = s.last else { return false }
        if ",&+/".contains(l) { return true }
        guard let w = s.split(whereSeparator: { $0.isWhitespace }).last else { return false }
        return connectors.contains(w.lowercased())
    }

    private static func isAllCapsTitle(_ s: String) -> Bool {
        let letters = s.filter { $0.isLetter }
        guard letters.count >= 3, s.count <= 40, wordCount(s) <= 5,
              !s.contains(where: { $0.isNumber }) else { return false }
        return s == s.uppercased() && s != s.lowercased()
    }
}

// MARK: - Applier (pure: returns the new lists)

enum RSImportDestination {
    case newList(name: String)
    case merge(listIndex: Int)
}

struct RSImportPlan {
    var destination: RSImportDestination
    var defaultCategory: String
    var policy: RSImportDuplicatePolicy
}

struct RSImportOutcome {
    var lists: [CODList]
    var activeIndex: Int
    var listName = ""
    var added = 0
    var updated = 0
    var skipped = 0
    var categoriesCreated = 0

    var summary: String {
        var parts = ["\(added) item\(added == 1 ? "" : "s") → “\(listName)”"]
        if updated > 0 { parts.append("\(updated) updated") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        return "Imported " + parts.joined(separator: " · ")
    }
}

enum RSImportApplier {

    static func uniqueListName(_ base: String, in lists: [CODList]) -> String {
        let existing = Set(lists.map { RSSmartListEngine.key($0.name) })
        guard existing.contains(RSSmartListEngine.key(base)) else { return base }
        var n = 2
        while existing.contains(RSSmartListEngine.key("\(base) \(n)")) { n += 1 }
        return "\(base) \(n)"
    }

    static func apply(_ sections: [RSImportSection], to source: [CODList], plan: RSImportPlan) -> RSImportOutcome {
        var lists = source
        let target: Int
        var isMerge = false
        switch plan.destination {
        case .newList(let name):
            lists.append(CODList(name: name))
            target = lists.count - 1
        case .merge(let index):
            guard lists.indices.contains(index) else { return RSImportOutcome(lists: source, activeIndex: 0) }
            target = index
            isMerge = true
        }

        var out = RSImportOutcome(lists: [], activeIndex: target)
        out.listName = lists[target].name
        var list = lists[target]
        let trimmedDefault = plan.defaultCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmedDefault.isEmpty ? "General" : trimmedDefault

        for section in sections {
            let incoming = section.items.filter { $0.included }
            guard !incoming.isEmpty else { continue }

            let raw = section.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let catName = raw.isEmpty ? fallback : raw
            let catKey = RSSmartListEngine.key(catName)
            let ci: Int
            if let i = list.categories.firstIndex(where: { RSSmartListEngine.key($0.name) == catKey }) {
                ci = i
            } else {
                list.categories.append(CODCategory(name: catName))
                ci = list.categories.count - 1
                out.categoriesCreated += 1
            }

            for it in incoming {
                let value = it.combinedValue
                let k = RSSmartListEngine.key(it.name)
                if isMerge, let j = list.categories[ci].items.firstIndex(where: { RSSmartListEngine.key($0.name) == k }) {
                    switch plan.policy {
                    case .skip:
                        out.skipped += 1
                        continue
                    case .update:
                        if !value.isEmpty { list.categories[ci].items[j].value = value }
                        if it.isChecked { list.categories[ci].items[j].isChecked = true }
                        out.updated += 1
                        continue
                    case .keepBoth:
                        break
                    }
                }
                var item = CODItem(name: it.name, value: value)
                item.isChecked = it.isChecked
                list.categories[ci].items.append(item)
                out.added += 1
            }
        }

        lists[target] = list
        out.lists = lists
        return out
    }
}

// MARK: - Undo snapshot

enum RSImportUndoStore {
    struct Snapshot: Codable {
        var lists: [CODList]
        var activeIndex: Int
        var date: Date
        var summary: String
    }

    private static let key = "RSCod.smartImport.undoSnapshot"

    static var hasSnapshot: Bool { UserDefaults.standard.data(forKey: key) != nil }

    static func save(lists: [CODList], activeIndex: Int, summary: String) {
        let snap = Snapshot(lists: lists, activeIndex: activeIndex, date: Date(), summary: summary)
        if let data = try? JSONEncoder().encode(snap) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func load() -> Snapshot? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

// MARK: - Smart Import Screen

final class RSCodSmartImportViewController: UIViewController,
    UITextViewDelegate, UITableViewDataSource, UITableViewDelegate,
    UIDocumentPickerDelegate, UITextFieldDelegate {

    private enum Tab { case paste, preview }

    // MARK: Input

    private var lists: [CODList]
    private var activeIndex: Int
    private let onCommit: (_ lists: [CODList], _ activeIndex: Int, _ summary: String) -> Void

    // MARK: State

    private var options = RSImportOptions.load()
    private var result = RSImportResult()
    private var currentTab: Tab = .paste
    private var parseGeneration = 0
    private var appliedGeneration = -1
    private var parseWork: DispatchWorkItem?
    private let parseQueue = DispatchQueue(label: "rs.cod.smartimport.parse", qos: .userInitiated)
    private var previewEdited = false
    private var didImport = false
    private var restoredDraft = false
    private var lastDraftSave = Date.distantPast
    private var lastHeaderWidth: CGFloat = 0
    private var toggleKeyPaths: [WritableKeyPath<RSImportOptions, Bool>] = []

    // Destination
    private var destinationIsNew = true
    private var newListName = ""
    private var mergeListIndex = 0
    private var defaultCategoryName = "General"
    private var duplicatePolicy: RSImportDuplicatePolicy = .skip
    private var existingKeys: [String: Set<String>] = [:]

    private static let draftKey = "RSCod.smartImport.draft"
    private static let syncListName = "📋 TASK Sync"
    private static let maxHighlightLength = 300_000
    private static let basicKinds: Set<RSHighlightKind> = [.bullet, .checkbox, .checked, .header, .ignored, .doneName, .duplicate]
    private static let quickBullets = ["- ", "• ", "* ", "+ "]

    // MARK: UI

    private let tabControl = UISegmentedControl(items: ["Paste", "Preview"])
    private let moreButton = UIBarButtonItem(title: nil, image: UIImage(systemName: "ellipsis.circle"), primaryAction: nil, menu: nil)

    private let pasteStack = UIStackView()
    private let chipScroll = UIScrollView()
    private let chipStack = UIStackView()
    private let legendLabel = UILabel()
    private let textView = UITextView()
    private let emptyOverlay = RSImportPassthroughView()

    private let previewContainer = UIView()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let headerContainer = UIView()
    private let statsCountLabel = UILabel()
    private let statsDetailLabel = UILabel()
    private let destSegment = UISegmentedControl(items: ["New List", "Merge into List"])
    private let listNameField = UITextField()
    private let mergeListButton = UIButton(type: .system)
    private let categoryButton = UIButton(type: .system)
    private let dupSegment = UISegmentedControl(items: RSImportDuplicatePolicy.allCases.map { $0.title })
    private var listNameRow = UIView()
    private var mergeListRow = UIView()
    private var categoryRow = UIView()
    private var dupRow = UIView()

    private let bottomBar = UIView()
    private let bottomStatsLabel = UILabel()
    private let primaryButton = UIButton(type: .system)

    // MARK: Init

    init(lists: [CODList], activeIndex: Int,
         onCommit: @escaping (_ lists: [CODList], _ activeIndex: Int, _ summary: String) -> Void) {
        self.lists = lists
        self.activeIndex = lists.isEmpty ? 0 : max(0, min(activeIndex, lists.count - 1))
        self.onCommit = onCommit
        super.init(nibName: nil, bundle: nil)
        let eligible = mergeEligible
        mergeListIndex = eligible.contains(self.activeIndex) ? self.activeIndex : (eligible.first ?? 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Ready-to-present sheet.
    static func makeNavigationController(
        lists: [CODList], activeIndex: Int,
        onCommit: @escaping (_ lists: [CODList], _ activeIndex: Int, _ summary: String) -> Void
    ) -> UINavigationController {
        let vc = RSCodSmartImportViewController(lists: lists, activeIndex: activeIndex, onCommit: onCommit)
        let nav = UINavigationController(rootViewController: vc)
        nav.overrideUserInterfaceStyle = .dark
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    private var mergeEligible: [Int] {
        lists.indices.filter { lists[$0].name != Self.syncListName }
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = CODDS.bgPrimary
        let bg = CODDS.makeBackground()
        bg.frame = view.bounds
        view.insertSubview(bg, at: 0)

        setupNavigation()
        setupPasteArea()
        setupPreviewArea()
        setupBottomBar()
        setupConstraints()

        rebuildChips()
        refreshLegend()
        restoreDraft()
        showTab(.paste)
        refreshDestinationUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if restoredDraft {
            restoredDraft = false
            flash("Draft restored")
        }
        updateBottomBar()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !didImport { saveDraft(force: true) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if abs(tableView.bounds.width - lastHeaderWidth) > 0.5 {
            lastHeaderWidth = tableView.bounds.width
            layoutTableHeader()
        }
    }

    // MARK: Setup

    private func setupNavigation() {
        let ap = UINavigationBarAppearance()
        ap.configureWithTransparentBackground()
        ap.titleTextAttributes = [.foregroundColor: CODDS.textPrimary]
        navigationItem.standardAppearance = ap
        navigationItem.scrollEdgeAppearance = ap
        navigationItem.compactAppearance = ap
        navigationController?.navigationBar.tintColor = CODDS.accent

        tabControl.selectedSegmentIndex = 0
        styleSegment(tabControl)
        tabControl.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.widthAnchor.constraint(equalToConstant: 220).isActive = true
        navigationItem.titleView = tabControl

        navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain,
                                                           target: self, action: #selector(closeTapped))
        moreButton.tintColor = CODDS.accent
        navigationItem.rightBarButtonItem = moreButton
    }

    private func setupPasteArea() {
        pasteStack.axis = .vertical
        pasteStack.spacing = 8
        pasteStack.isLayoutMarginsRelativeArrangement = true
        pasteStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16)
        pasteStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pasteStack)

        // Option chips
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.alwaysBounceHorizontal = true
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true
        chipStack.axis = .horizontal
        chipStack.spacing = 8
        chipStack.alignment = .center
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor),
            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipStack.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),
        ])
        pasteStack.addArrangedSubview(chipScroll)

        // Highlight legend (Advanced)
        legendLabel.numberOfLines = 1
        legendLabel.adjustsFontSizeToFitWidth = true
        legendLabel.minimumScaleFactor = 0.7
        pasteStack.addArrangedSubview(legendLabel)

        // Editor
        textView.backgroundColor = UIColor(white: 1, alpha: 0.04)
        textView.layer.cornerRadius = CODDS.radiusGroup
        textView.layer.borderWidth = 1
        textView.layer.borderColor = CODDS.border.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        textView.font = .systemFont(ofSize: 15)
        textView.textColor = CODDS.textPrimary
        textView.tintColor = CODDS.accent
        textView.keyboardAppearance = .dark
        textView.keyboardDismissMode = .interactive
        textView.alwaysBounceVertical = true
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.autocapitalizationType = .sentences
        textView.textAlignment = .natural
        textView.delegate = self
        textView.inputAccessoryView = makeAccessoryBar()
        textView.typingAttributes = baseAttributes
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        pasteStack.addArrangedSubview(textView)

        buildEmptyOverlay()
        view.addSubview(emptyOverlay)
    }

    private func setupPreviewArea() {
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewContainer)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorColor = CODDS.border
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 52, bottom: 0, right: 0)
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.showsVerticalScrollIndicator = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.sectionHeaderTopPadding = 2
        tableView.register(RSImportPreviewCell.self, forCellReuseIdentifier: RSImportPreviewCell.reuseID)
        previewContainer.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
        ])

        buildHeader()

        let tip = UILabel()
        tip.text = "Tap to edit · Swipe right to exclude · Long-press to swap, join or move"
        tip.font = .systemFont(ofSize: 12)
        tip.textColor = CODDS.textMuted
        tip.textAlignment = .center
        tip.numberOfLines = 0
        tip.frame = CGRect(x: 0, y: 0, width: 320, height: 48)
        tableView.tableFooterView = tip
    }

    private func setupBottomBar() {
        let fill = CODDS.bgCard.withAlphaComponent(0.97)
        bottomBar.backgroundColor = fill
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        let filler = UIView()
        filler.backgroundColor = fill
        filler.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filler)

        let hairline = UIView()
        hairline.backgroundColor = CODDS.border
        hairline.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(hairline)

        bottomStatsLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        bottomStatsLabel.textColor = CODDS.textSecond
        bottomStatsLabel.numberOfLines = 2
        bottomStatsLabel.translatesAutoresizingMaskIntoConstraints = false
        bottomStatsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bottomBar.addSubview(bottomStatsLabel)

        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        primaryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        bottomBar.addSubview(primaryButton)

        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            filler.topAnchor.constraint(equalTo: bottomBar.bottomAnchor),
            filler.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filler.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filler.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hairline.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            hairline.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            primaryButton.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 10),
            primaryButton.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor, constant: -10),
            primaryButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            primaryButton.heightAnchor.constraint(equalToConstant: 46),
            primaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),

            bottomStatsLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 16),
            bottomStatsLabel.centerYAnchor.constraint(equalTo: primaryButton.centerYAnchor),
            bottomStatsLabel.trailingAnchor.constraint(lessThanOrEqualTo: primaryButton.leadingAnchor, constant: -12),
        ])
    }

    private func setupConstraints() {
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            pasteStack.topAnchor.constraint(equalTo: safe.topAnchor),
            pasteStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pasteStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pasteStack.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            previewContainer.topAnchor.constraint(equalTo: safe.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            emptyOverlay.centerXAnchor.constraint(equalTo: textView.centerXAnchor),
            emptyOverlay.centerYAnchor.constraint(equalTo: textView.centerYAnchor, constant: -8),
            emptyOverlay.widthAnchor.constraint(lessThanOrEqualTo: textView.widthAnchor, constant: -24),
        ])
    }

    // MARK: Editor attributes

    private var baseAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.alignment = .natural
        p.baseWritingDirection = .natural
        return [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: CODDS.textPrimary, .paragraphStyle: p]
    }

    private func highlightAttributes(_ kind: RSHighlightKind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .bullet, .checkbox, .separator:
            return [.foregroundColor: CODDS.textMuted]
        case .checked:
            return [.foregroundColor: CODDS.success]
        case .header:
            return [.foregroundColor: CODDS.cod, .font: CODDS.rounded(16, .bold)]
        case .name:
            return [.foregroundColor: CODDS.textPrimary, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)]
        case .doneName:
            return [.foregroundColor: CODDS.textSecond,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: CODDS.textMuted]
        case .value:
            return [.foregroundColor: CODDS.accent, .backgroundColor: CODDS.accentDim,
                    .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .semibold)]
        case .note:
            return [.foregroundColor: CODDS.blue, .font: UIFont.italicSystemFont(ofSize: 15)]
        case .ignored:
            return [.foregroundColor: CODDS.textMuted.withAlphaComponent(0.6)]
        case .duplicate:
            return [.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: CODDS.danger]
        }
    }

    private func applyHighlights() {
        guard textView.markedTextRange == nil else { return }
        let storage = textView.textStorage
        let len = storage.length
        guard len == result.sourceLength else { return }
        let base = baseAttributes
        storage.beginEditing()
        storage.setAttributes(base, range: NSRange(location: 0, length: len))
        if len > 0, len <= Self.maxHighlightLength {
            var cache: [RSHighlightKind: [NSAttributedString.Key: Any]] = [:]
            for h in result.highlights {
                guard h.range.location != NSNotFound, h.range.length > 0, NSMaxRange(h.range) <= len else { continue }
                if !options.advanced && !Self.basicKinds.contains(h.kind) { continue }
                let attrs: [NSAttributedString.Key: Any]
                if let cached = cache[h.kind] {
                    attrs = cached
                } else {
                    attrs = highlightAttributes(h.kind)
                    cache[h.kind] = attrs
                }
                storage.addAttributes(attrs, range: h.range)
            }
        }
        storage.endEditing()
        textView.typingAttributes = base
    }

    private func legendText() -> NSAttributedString {
        let s = NSMutableAttributedString()
        func add(_ t: String, _ a: [NSAttributedString.Key: Any]) {
            s.append(NSAttributedString(string: t, attributes: a))
            s.append(NSAttributedString(string: "   ", attributes: [.font: UIFont.systemFont(ofSize: 12)]))
        }
        add("Header", [.foregroundColor: CODDS.cod, .font: CODDS.rounded(12, .bold)])
        add("Item", [.foregroundColor: CODDS.textPrimary, .font: UIFont.systemFont(ofSize: 12, weight: .semibold)])
        add(" Value ", [.foregroundColor: CODDS.accent, .backgroundColor: CODDS.accentDim,
                        .font: UIFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)])
        add("Note", [.foregroundColor: CODDS.blue, .font: UIFont.italicSystemFont(ofSize: 12)])
        add("Done", [.foregroundColor: CODDS.textSecond, .font: UIFont.systemFont(ofSize: 12),
                     .strikethroughStyle: NSUnderlineStyle.single.rawValue])
        add("Duplicate", [.foregroundColor: CODDS.textSecond, .font: UIFont.systemFont(ofSize: 12),
                          .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                          .underlineColor: CODDS.danger])
        return s
    }

    private func refreshLegend() {
        legendLabel.attributedText = legendText()
        legendLabel.isHidden = !options.advanced
    }

    // MARK: Chips

    private func styleChip(_ b: UIButton, title: String, icon: String?, on: Bool, enabled: Bool, trailingIcon: Bool = false) {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        if let icon {
            cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            cfg.imagePadding = 5
            cfg.imagePlacement = trailingIcon ? .trailing : .leading
        }
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 11, bottom: 0, trailing: 11)
        cfg.baseForegroundColor = on ? CODDS.accent : CODDS.textSecond
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        cfg.background.backgroundColor = on ? CODDS.accent.withAlphaComponent(0.16) : CODDS.bgInput
        cfg.background.strokeColor = on ? CODDS.accent.withAlphaComponent(0.4) : CODDS.border
        cfg.background.strokeWidth = 1
        cfg.background.cornerRadius = 10
        b.configuration = cfg
        b.isEnabled = enabled
        b.alpha = enabled ? 1 : 0.4
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true
    }

    private func rebuildChips() {
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        toggleKeyPaths.removeAll()

        let mode = UIButton(type: .system)
        styleChip(mode, title: options.splitMode.title, icon: "chevron.down", on: true, enabled: true, trailingIcon: true)
        mode.menu = UIMenu(title: "Line Detection", children: RSImportSplitMode.allCases.map { m in
            UIAction(title: m.title, subtitle: m.hint, image: UIImage(systemName: m.icon),
                     state: m == options.splitMode ? .on : .off) { [weak self] _ in
                self?.options.splitMode = m
                self?.optionsChanged()
            }
        })
        mode.showsMenuAsPrimaryAction = true
        chipStack.addArrangedSubview(mode)

        let specs: [(String, String, WritableKeyPath<RSImportOptions, Bool>, Bool)] = [
            ("Advanced", "sparkles", \.advanced, true),
            ("Headers", "number", \.detectHeaders, true),
            ("Sub-items → Notes", "text.append", \.subItemsAsNotes, options.advanced),
            ("Trailing Values", "textformat.123", \.trailingValues, options.advanced),
            ("Done Marks", "checkmark.square", \.detectChecked, true),
            ("Remove Duplicates", "square.on.square", \.removeDuplicates, true),
            ("Capitalize", "textformat", \.capitalize, true),
        ]
        for (i, spec) in specs.enumerated() {
            let b = UIButton(type: .system)
            styleChip(b, title: spec.0, icon: spec.1, on: options[keyPath: spec.2], enabled: spec.3)
            b.tag = i
            b.addTarget(self, action: #selector(toggleChipTapped(_:)), for: .touchUpInside)
            toggleKeyPaths.append(spec.2)
            chipStack.addArrangedSubview(b)
        }
    }

    @objc private func toggleChipTapped(_ sender: UIButton) {
        guard toggleKeyPaths.indices.contains(sender.tag) else { return }
        options[keyPath: toggleKeyPaths[sender.tag]].toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        optionsChanged()
    }

    private func optionsChanged() {
        options.save()
        let offset = chipScroll.contentOffset
        rebuildChips()
        chipScroll.layoutIfNeeded()
        chipScroll.contentOffset = offset
        refreshLegend()
        scheduleParse(delay: 0)
    }

    // MARK: Empty overlay

    private var canScanText: Bool {
        textView.canPerformAction(#selector(UIResponder.captureTextFromCamera(_:)), withSender: nil)
    }

    private func buildEmptyOverlay() {
        emptyOverlay.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(systemName: "text.badge.plus",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 38, weight: .light)))
        icon.tintColor = CODDS.textMuted
        icon.contentMode = .scaleAspectFit

        let title = UILabel()
        title.text = "Paste any list"
        title.font = CODDS.rounded(20, .bold)
        title.textColor = CODDS.textSecond
        title.textAlignment = .center

        let sub = UILabel()
        sub.text = "Bullets, numbers, checklists, notes or plain lines.\nThe smart engine finds where every item ends."
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = CODDS.textMuted
        sub.textAlignment = .center
        sub.numberOfLines = 0

        var pcfg = UIButton.Configuration.filled()
        pcfg.title = "Paste from Clipboard"
        pcfg.image = UIImage(systemName: "doc.on.clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        pcfg.imagePadding = 6
        pcfg.baseBackgroundColor = CODDS.accent
        pcfg.baseForegroundColor = .white
        pcfg.cornerStyle = .medium
        pcfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 18, bottom: 11, trailing: 18)
        let paste = UIButton(configuration: pcfg, primaryAction: UIAction { [weak self] _ in self?.pasteFromClipboard() })

        var quick: [UIButton] = []
        if canScanText {
            quick.append(smallTintedButton("Scan", "text.viewfinder") { [weak self] in self?.scanText() })
        }
        quick.append(smallTintedButton("Open File", "doc") { [weak self] in self?.openFile() })
        quick.append(smallTintedButton("Example", "wand.and.stars") { [weak self] in self?.loadExample() })
        let row = UIStackView(arrangedSubviews: quick)
        row.axis = .horizontal
        row.spacing = 8

        let stack = UIStackView(arrangedSubviews: [icon, title, sub, paste, row])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(16, after: sub)
        stack.setCustomSpacing(10, after: paste)
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyOverlay.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: emptyOverlay.topAnchor),
            stack.bottomAnchor.constraint(equalTo: emptyOverlay.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: emptyOverlay.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: emptyOverlay.trailingAnchor),
            sub.widthAnchor.constraint(lessThanOrEqualToConstant: 290),
        ])
    }

    private func smallTintedButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> UIButton {
        var cfg = UIButton.Configuration.tinted()
        cfg.title = title
        cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.imagePadding = 5
        cfg.baseBackgroundColor = CODDS.accent
        cfg.baseForegroundColor = CODDS.accent
        cfg.cornerStyle = .medium
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        return UIButton(configuration: cfg, primaryAction: UIAction { _ in action() })
    }

    private func updateEmptyState() {
        let empty = (textView.text ?? "").isEmpty
        emptyOverlay.isHidden = !(empty && currentTab == .paste && !textView.isFirstResponder)
    }

    // MARK: Keyboard accessory (quick formatting)

    private func makeAccessoryBar() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 46),
                              inputViewStyle: .keyboard)
        bar.autoresizingMask = .flexibleWidth

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center

        let specs: [(String, String?, Selector)] = [
            ("list.bullet", "Bullet", #selector(accBullet)),
            ("checklist", "Task", #selector(accTask)),
            ("number", "Header", #selector(accHeader)),
            ("equal.circle", "Value", #selector(accValue)),
            ("increase.indent", nil, #selector(accIndent)),
            ("decrease.indent", nil, #selector(accOutdent)),
        ]
        for s in specs { stack.addArrangedSubview(accessoryButton(icon: s.0, title: s.1, action: s.2)) }
        let done = accessoryButton(icon: "keyboard.chevron.compact.down", title: nil, action: #selector(accDismiss))

        [scroll, done].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview($0)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -6),
            done.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            done.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        return bar
    }

    private func accessoryButton(icon: String, title: String?, action: Selector) -> UIButton {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        if let title {
            cfg.title = title
            cfg.imagePadding = 5
        }
        cfg.baseForegroundColor = CODDS.textPrimary
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            return out
        }
        cfg.background.backgroundColor = UIColor(white: 1, alpha: 0.10)
        cfg.background.cornerRadius = 8
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: action, for: .touchUpInside)
        return b
    }

    private static func splitIndent(_ s: String) -> (String, String) {
        let ind = s.prefix(while: { $0 == " " || $0 == "\t" })
        return (String(ind), String(s.dropFirst(ind.count)))
    }

    private static func stripQuickBullet(_ s: String) -> String? {
        for p in quickBullets where s.hasPrefix(p) { return String(s.dropFirst(p.count)) }
        return nil
    }

    private static func isBlankLine(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func accBullet() {
        transformLines { line in
            guard !Self.isBlankLine(line) else { return line }
            let (ind, rest) = Self.splitIndent(line)
            if let stripped = Self.stripQuickBullet(rest) { return ind + stripped }
            return ind + "- " + rest
        }
    }

    @objc private func accTask() {
        transformLines { line in
            guard !Self.isBlankLine(line) else { return line }
            let (ind, rest) = Self.splitIndent(line)
            let body = Self.stripQuickBullet(rest) ?? rest
            if body.hasPrefix("[ ] ") { return ind + "- [x] " + String(body.dropFirst(4)) }
            if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") { return ind + "- " + String(body.dropFirst(4)) }
            return ind + "- [ ] " + body
        }
    }

    @objc private func accHeader() {
        transformLines { line in
            guard !Self.isBlankLine(line) else { return line }
            let (ind, rest) = Self.splitIndent(line)
            if rest.hasPrefix("# ") { return ind + String(rest.dropFirst(2)) }
            return "# " + (Self.stripQuickBullet(rest) ?? rest)
        }
    }

    @objc private func accValue() { textView.insertText(": ") }

    @objc private func accIndent() {
        transformLines { line in Self.isBlankLine(line) ? line : "  " + line }
    }

    @objc private func accOutdent() {
        transformLines { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            if line.hasPrefix("  ") { return String(line.dropFirst(2)) }
            if line.hasPrefix(" ") { return String(line.dropFirst()) }
            return line
        }
    }

    @objc private func accDismiss() { textView.resignFirstResponder() }

    /// Applies `f` to every line touched by the selection as ONE undoable edit.
    private func transformLines(_ f: (String) -> String) {
        let ns = (textView.text ?? "") as NSString
        var sel = textView.selectedRange
        if sel.location == NSNotFound || sel.location > ns.length { sel = NSRange(location: ns.length, length: 0) }
        sel.length = min(sel.length, ns.length - sel.location)
        let block = ns.lineRange(for: sel)
        let blockNS = ns.substring(with: block) as NSString
        var coreLen = blockNS.length
        while coreLen > 0 {
            let c = blockNS.character(at: coreLen - 1)
            if c == 0x0A || c == 0x0D { coreLen -= 1 } else { break }
        }
        let core = blockNS.substring(to: coreLen)
        let tail = blockNS.substring(from: coreLen)
        let newCore = core.components(separatedBy: "\n").map(f).joined(separator: "\n")
        replaceText(in: block, with: newCore + tail)
        let newLen = (newCore as NSString).length
        textView.selectedRange = sel.length == 0
            ? NSRange(location: block.location + newLen, length: 0)
            : NSRange(location: block.location, length: newLen)
        UISelectionFeedbackGenerator().selectionChanged()
        textChanged()
    }

    private func replaceText(in range: NSRange, with string: String) {
        if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
           let end = textView.position(from: start, offset: range.length),
           let tr = textView.textRange(from: start, to: end) {
            textView.replace(tr, withText: string)
        } else {
            let ns = (textView.text ?? "") as NSString
            textView.text = ns.replacingCharacters(in: range, with: string)
        }
    }

    // MARK: Text input

    func textViewDidChange(_ textView: UITextView) { textChanged() }
    func textViewDidBeginEditing(_ textView: UITextView) { updateEmptyState() }
    func textViewDidEndEditing(_ textView: UITextView) {
        DispatchQueue.main.async { [weak self] in self?.updateEmptyState() }
    }

    private func textChanged() {
        updateEmptyState()
        scheduleParse()
    }

    private func insertIntoEditor(_ s: String, replaceAll: Bool) {
        let ns = (textView.text ?? "") as NSString
        var range: NSRange
        if replaceAll {
            range = NSRange(location: 0, length: ns.length)
        } else if textView.isFirstResponder {
            range = textView.selectedRange
        } else {
            range = NSRange(location: ns.length, length: 0)
        }
        if range.location == NSNotFound || NSMaxRange(range) > ns.length { range = NSRange(location: ns.length, length: 0) }
        var insert = s
        if !replaceAll, range.location > 0 {
            let prev = ns.character(at: range.location - 1)
            if prev != 0x0A && prev != 0x0D { insert = "\n" + insert }
        }
        replaceText(in: range, with: insert)
        textChanged()
    }

    private func pasteFromClipboard() {
        guard let s = UIPasteboard.general.string, !s.isEmpty else {
            flash("Clipboard has no text")
            return
        }
        insertIntoEditor(s, replaceAll: false)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func scanText() {
        textView.becomeFirstResponder()
        textView.captureTextFromCamera(nil)
    }

    private func openFile() {
        var types: [UTType] = [.plainText, .text, .commaSeparatedText, .tabSeparatedText, .rtf]
        for ext in ["md", "markdown", "taskpaper", "txt"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = Self.readText(at: url), !text.isEmpty else {
            flash("Couldn't read that file")
            return
        }
        insertIntoEditor(text, replaceAll: (textView.text ?? "").isEmpty)
        flash("Loaded \(url.lastPathComponent)")
    }

    private static func readText(at url: URL) -> String? {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 5_000_000 { return nil }
        if url.pathExtension.lowercased() == "rtf",
           let a = try? NSAttributedString(url: url,
                                           options: [.documentType: NSAttributedString.DocumentType.rtf],
                                           documentAttributes: nil) {
            return a.string
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        for enc in [String.Encoding.utf8, .utf16, .windowsCP1252, .isoLatin1] {
            if let s = String(data: data, encoding: enc) { return s }
        }
        return nil
    }

    private func loadExample() {
        insertIntoEditor(Self.exampleText, replaceAll: true)
        flash("Example loaded — try Preview")
    }

    private func confirmClear() {
        let a = UIAlertController(title: "Clear Text?", message: "The pasted text and its draft will be removed.",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let len = ((self.textView.text ?? "") as NSString).length
            self.replaceText(in: NSRange(location: 0, length: len), with: "")
            self.clearDraft()
            self.textChanged()
        })
        present(a, animated: true)
    }

    // MARK: Draft

    private func saveDraft(force: Bool = false) {
        guard !didImport else { return }
        if !force, Date().timeIntervalSince(lastDraftSave) < 2 { return }
        lastDraftSave = Date()
        let t = textView.text ?? ""
        if t.isEmpty || t.utf16.count > 400_000 {
            UserDefaults.standard.removeObject(forKey: Self.draftKey)
        } else {
            UserDefaults.standard.set(t, forKey: Self.draftKey)
        }
    }

    private func clearDraft() { UserDefaults.standard.removeObject(forKey: Self.draftKey) }

    private func restoreDraft() {
        guard let d = UserDefaults.standard.string(forKey: Self.draftKey), !d.isEmpty else { return }
        textView.text = d
        restoredDraft = true
        updateEmptyState()
        scheduleParse(delay: 0)
    }

    // MARK: Parsing

    private func scheduleParse(delay: TimeInterval = 0.22) {
        parseWork?.cancel()
        parseGeneration += 1
        let gen = parseGeneration
        let text = textView.text ?? ""
        let opts = options
        let work = DispatchWorkItem { [weak self] in
            let r = RSSmartListEngine.parse(text, options: opts)
            DispatchQueue.main.async {
                guard let self, gen == self.parseGeneration else { return }
                self.apply(r, generation: gen)
            }
        }
        parseWork = work
        parseQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func parseNowIfNeeded() {
        guard appliedGeneration != parseGeneration else { return }
        parseWork?.cancel()
        parseWork = nil
        let r = RSSmartListEngine.parse(textView.text ?? "", options: options)
        apply(r, generation: parseGeneration)
    }

    private func apply(_ r: RSImportResult, generation: Int) {
        appliedGeneration = generation
        let hadEdits = previewEdited && !result.items.isEmpty
        result = r
        previewEdited = false
        applyHighlights()
        refreshDestinationUI()
        refreshNavMenu()
        saveDraft()
        if hadEdits { flash("Preview edits were reset by the text change") }
    }

    // MARK: Tabs

    @objc private func tabChanged() {
        showTab(tabControl.selectedSegmentIndex == 1 ? .preview : .paste)
    }

    private func showTab(_ t: Tab) {
        if t == .preview {
            parseNowIfNeeded()
            if result.items.isEmpty {
                tabControl.selectedSegmentIndex = 0
                flash((textView.text ?? "").isEmpty ? "Paste some text first" : "No items detected")
                return
            }
            view.endEditing(true)
        }
        currentTab = t
        tabControl.selectedSegmentIndex = t == .preview ? 1 : 0
        pasteStack.isHidden = t != .paste
        previewContainer.isHidden = t != .preview
        updateEmptyState()
        if t == .preview {
            refreshDestinationUI()
            tableView.reloadData()
        }
        updateBottomBar()
        refreshNavMenu()
    }

    @objc private func closeTapped() {
        view.endEditing(true)
        saveDraft(force: true)
        dismiss(animated: true)
    }

    @objc private func primaryTapped() {
        switch currentTab {
        case .paste:
            if (textView.text ?? "").isEmpty {
                pasteFromClipboard()
                return
            }
            showTab(.preview)
        case .preview:
            performImport()
        }
    }

    // MARK: Nav menu

    private func refreshNavMenu() {
        var groups: [UIMenuElement] = []
        if currentTab == .paste {
            var input: [UIMenuElement] = [
                UIAction(title: "Paste from Clipboard", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                    self?.pasteFromClipboard()
                },
            ]
            if canScanText {
                input.append(UIAction(title: "Scan Text with Camera", image: UIImage(systemName: "text.viewfinder")) { [weak self] _ in
                    self?.scanText()
                })
            }
            input.append(UIAction(title: "Open Text File…", image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.openFile()
            })
            input.append(UIAction(title: "Try Example", image: UIImage(systemName: "wand.and.stars")) { [weak self] _ in
                self?.loadExample()
            })
            groups.append(UIMenu(title: "", options: .displayInline, children: input))
            if !(textView.text ?? "").isEmpty {
                groups.append(UIMenu(title: "", options: .displayInline, children: [
                    UIAction(title: "Clear Text", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.confirmClear()
                    },
                ]))
            }
        } else {
            groups.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: "Include All", image: UIImage(systemName: "eye")) { [weak self] _ in
                    self?.bulk { $0.included = true }
                },
                UIAction(title: "Exclude Duplicates", image: UIImage(systemName: "square.on.square")) { [weak self] _ in
                    self?.bulk { if $0.isDuplicate { $0.included = false } }
                },
                UIAction(title: "Exclude Done Items", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                    self?.bulk { if $0.isChecked { $0.included = false } }
                },
                UIAction(title: "Mark All Not Done", image: UIImage(systemName: "circle")) { [weak self] _ in
                    self?.bulk { $0.isChecked = false }
                },
                UIAction(title: "Sort A → Z", image: UIImage(systemName: "arrow.up.arrow.down")) { [weak self] _ in
                    self?.sortSections()
                },
            ]))
            groups.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: "Copy Cleaned List", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.copyAsText()
                },
            ]))
        }

        var more: [UIMenuElement] = [
            UIAction(title: "Formatting Guide", image: UIImage(systemName: "questionmark.circle")) { [weak self] _ in
                self?.showGuide()
            },
        ]
        if RSImportUndoStore.hasSnapshot {
            more.append(UIAction(title: "Undo Last Import", image: UIImage(systemName: "arrow.uturn.backward"),
                                 attributes: .destructive) { [weak self] _ in
                self?.confirmUndoLastImport()
            })
        }
        groups.append(UIMenu(title: "", options: .displayInline, children: more))
        moreButton.menu = UIMenu(title: "", children: groups)
    }

    private func showGuide() {
        let nav = UINavigationController(rootViewController: RSImportGuideViewController())
        nav.overrideUserInterfaceStyle = .dark
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func confirmUndoLastImport() {
        guard let snap = RSImportUndoStore.load() else {
            flash("Nothing to undo")
            return
        }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        let when = f.localizedString(for: snap.date, relativeTo: Date())
        let a = UIAlertController(
            title: "Undo Last Import?",
            message: "Restores all lists to how they were before “\(snap.summary)” (\(when)). Changes made since then will be lost.",
            preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Undo Import", style: .destructive) { [weak self] _ in
            guard let self else { return }
            RSImportUndoStore.clear()
            self.didImport = true      // keep the current draft untouched
            self.saveDraftBeforeLeaving()
            self.onCommit(snap.lists, snap.activeIndex, "Import undone")
            self.dismiss(animated: true)
        })
        present(a, animated: true)
    }

    private func saveDraftBeforeLeaving() {
        let t = textView.text ?? ""
        if !t.isEmpty, t.utf16.count <= 400_000 { UserDefaults.standard.set(t, forKey: Self.draftKey) }
    }

    // MARK: Preview header (stats + destination)

    private func buildHeader() {
        // Stats card
        statsCountLabel.numberOfLines = 1
        statsDetailLabel.font = .systemFont(ofSize: 13)
        statsDetailLabel.textColor = CODDS.textSecond
        statsDetailLabel.numberOfLines = 0
        let statsStack = UIStackView(arrangedSubviews: [statsCountLabel, statsDetailLabel])
        statsStack.axis = .vertical
        statsStack.spacing = 3
        let statsCard = makeCard()
        embed(statsStack, in: statsCard, inset: 14)

        // Destination card
        styleSegment(destSegment)
        destSegment.selectedSegmentIndex = 0
        destSegment.addTarget(self, action: #selector(destinationChanged), for: .valueChanged)
        destSegment.heightAnchor.constraint(equalToConstant: 34).isActive = true

        styleField(listNameField)
        listNameRow = fieldRow("List Name", listNameField)

        styleMenuButton(mergeListButton)
        mergeListRow = fieldRow("Into List", mergeListButton)

        styleMenuButton(categoryButton)
        categoryButton.addTarget(self, action: #selector(categoryButtonTapped), for: .touchUpInside)
        categoryRow = fieldRow("Items Without a Header Go To", categoryButton)

        styleSegment(dupSegment)
        dupSegment.selectedSegmentIndex = duplicatePolicy.rawValue
        dupSegment.addTarget(self, action: #selector(dupPolicyChanged), for: .valueChanged)
        dupSegment.heightAnchor.constraint(equalToConstant: 32).isActive = true
        dupRow = fieldRow("If an Item Already Exists", dupSegment)

        let destStack = UIStackView(arrangedSubviews: [destSegment, listNameRow, mergeListRow, categoryRow, dupRow])
        destStack.axis = .vertical
        destStack.spacing = 14
        let destCard = makeCard()
        embed(destStack, in: destCard, inset: 14)

        let stack = UIStackView(arrangedSubviews: [statsCard, destCard])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -6),
        ])
    }

    private func layoutTableHeader() {
        let w = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        guard w > 0 else { return }
        headerContainer.frame.size.width = w
        let size = headerContainer.systemLayoutSizeFitting(
            CGSize(width: w, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        if tableView.tableHeaderView !== headerContainer
            || abs(headerContainer.frame.height - size.height) > 0.5 {
            headerContainer.frame = CGRect(x: 0, y: 0, width: w, height: size.height)
            tableView.tableHeaderView = headerContainer
        }
    }

    private func makeCard() -> UIView {
        let v = UIView()
        v.backgroundColor = CODDS.groupFill
        v.layer.cornerRadius = CODDS.radiusGroup
        v.layer.borderWidth = 1
        v.layer.borderColor = CODDS.border.cgColor
        return v
    }

    private func embed(_ child: UIView, in parent: UIView, inset: CGFloat) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    private func fieldRow(_ title: String, _ control: UIView) -> UIView {
        let l = UILabel()
        l.text = title.uppercased()
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = CODDS.textSecond
        let s = UIStackView(arrangedSubviews: [l, control])
        s.axis = .vertical
        s.spacing = 6
        return s
    }

    private func styleSegment(_ s: UISegmentedControl) {
        s.backgroundColor = CODDS.bgInput
        s.selectedSegmentTintColor = CODDS.accent
        s.setTitleTextAttributes([.foregroundColor: CODDS.textSecond,
                                  .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        s.setTitleTextAttributes([.foregroundColor: UIColor.white,
                                  .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
    }

    private func styleField(_ f: UITextField) {
        f.backgroundColor = CODDS.bgInput
        f.textColor = CODDS.textPrimary
        f.tintColor = CODDS.accent
        f.font = .systemFont(ofSize: 15)
        f.layer.cornerRadius = 10
        f.layer.borderWidth = 1
        f.layer.borderColor = CODDS.border.cgColor
        f.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 44))
        f.leftViewMode = .always
        f.clearButtonMode = .whileEditing
        f.returnKeyType = .done
        f.autocapitalizationType = .words
        f.keyboardAppearance = .dark
        f.delegate = self
        f.addTarget(self, action: #selector(listNameEdited), for: .editingChanged)
        f.translatesAutoresizingMaskIntoConstraints = false
        f.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    private func styleMenuButton(_ b: UIButton) {
        b.backgroundColor = CODDS.bgInput
        b.layer.cornerRadius = 10
        b.layer.borderWidth = 1
        b.layer.borderColor = CODDS.border.cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let chevron = UIImageView(image: UIImage(systemName: "chevron.up.chevron.down",
                                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor = CODDS.textMuted
        chevron.isUserInteractionEnabled = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -12),
            chevron.centerYAnchor.constraint(equalTo: b.centerYAnchor),
        ])
    }

    private func setMenuButtonTitle(_ b: UIButton, _ title: String, icon: String) {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        cfg.imagePadding = 8
        cfg.baseForegroundColor = CODDS.textPrimary
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 34)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            return out
        }
        b.configuration = cfg
        b.contentHorizontalAlignment = .leading
        b.tintColor = CODDS.accent
    }

    // MARK: Destination

    private var suggestedListName: String {
        let named = result.sections.compactMap { $0.name }
        if named.count == 1, !result.hasUnheaded { return named[0] }
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return "Imported \(f.string(from: Date()))"
    }

    @objc private func destinationChanged() {
        destinationIsNew = destSegment.selectedSegmentIndex == 0
        resetDefaultCategory()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshDestinationUI()
    }

    @objc private func dupPolicyChanged() {
        duplicatePolicy = RSImportDuplicatePolicy(rawValue: dupSegment.selectedSegmentIndex) ?? .skip
        refreshDestinationUI()
    }

    @objc private func listNameEdited() {
        newListName = listNameField.text ?? ""
        updateBottomBar()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func categoryButtonTapped() {
        guard destinationIsNew else { return }   // merge mode uses the menu
        promptDefaultCategory()
    }

    private func promptDefaultCategory() {
        prompt(title: "Default Category", message: "Items that appear before any header go here.",
               text: defaultCategoryName, placeholder: "Category name") { [weak self] name in
            self?.defaultCategoryName = name
            self?.refreshDestinationUI()
        }
    }

    private func resetDefaultCategory() {
        if destinationIsNew {
            defaultCategoryName = "General"
        } else if lists.indices.contains(mergeListIndex), let first = lists[mergeListIndex].categories.first {
            defaultCategoryName = first.name
        } else {
            defaultCategoryName = "Imported"
        }
    }

    private func makeMergeListMenu() -> UIMenu {
        let actions: [UIMenuElement] = mergeEligible.map { i in
            let list = lists[i]
            let count = list.categories.reduce(0) { $0 + $1.items.count }
            return UIAction(title: list.name,
                            subtitle: "\(list.categories.count) categor\(list.categories.count == 1 ? "y" : "ies") · \(count) items",
                            image: UIImage(systemName: i == activeIndex ? "star.fill" : "list.bullet.rectangle"),
                            state: i == mergeListIndex ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.mergeListIndex = i
                self.resetDefaultCategory()
                self.refreshDestinationUI()
            }
        }
        return UIMenu(title: "Merge into", children: actions)
    }

    private func makeCategoryMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        if lists.indices.contains(mergeListIndex) {
            children = lists[mergeListIndex].categories.map { cat in
                UIAction(title: cat.name, image: UIImage(systemName: "folder"),
                         state: RSSmartListEngine.key(cat.name) == RSSmartListEngine.key(defaultCategoryName) ? .on : .off) { [weak self] _ in
                    self?.defaultCategoryName = cat.name
                    self?.refreshDestinationUI()
                }
            }
        }
        let newCat = UIAction(title: "New Category…", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.promptDefaultCategory()
        }
        children.append(UIMenu(title: "", options: .displayInline, children: [newCat]))
        return UIMenu(title: "Items without a header", children: children)
    }

    private func refreshDestinationUI() {
        let canMerge = !mergeEligible.isEmpty
        destSegment.setEnabled(canMerge, forSegmentAt: 1)
        if !canMerge { destinationIsNew = true }
        destSegment.selectedSegmentIndex = destinationIsNew ? 0 : 1

        listNameRow.isHidden = !destinationIsNew
        mergeListRow.isHidden = destinationIsNew
        dupRow.isHidden = destinationIsNew
        categoryRow.isHidden = !result.hasUnheaded

        listNameField.attributedPlaceholder = NSAttributedString(
            string: suggestedListName, attributes: [.foregroundColor: CODDS.textMuted])

        if !destinationIsNew, lists.indices.contains(mergeListIndex) {
            setMenuButtonTitle(mergeListButton, lists[mergeListIndex].name, icon: "list.bullet.rectangle")
            mergeListButton.menu = makeMergeListMenu()
            mergeListButton.showsMenuAsPrimaryAction = true
        }

        setMenuButtonTitle(categoryButton, defaultCategoryName, icon: "folder")
        categoryButton.menu = destinationIsNew ? nil : makeCategoryMenu()
        categoryButton.showsMenuAsPrimaryAction = !destinationIsNew
        dupSegment.selectedSegmentIndex = duplicatePolicy.rawValue

        recomputeExisting()
        refreshStats()
        layoutTableHeader()
        if currentTab == .preview { tableView.reloadData() }
        updateBottomBar()
    }

    private func recomputeExisting() {
        existingKeys.removeAll()
        guard !destinationIsNew, lists.indices.contains(mergeListIndex) else { return }
        for cat in lists[mergeListIndex].categories {
            existingKeys[RSSmartListEngine.key(cat.name), default: []]
                .formUnion(cat.items.map { RSSmartListEngine.key($0.name) })
        }
    }

    private func exists(_ item: RSImportItem, in section: RSImportSection) -> Bool {
        guard !destinationIsNew else { return false }
        let cat = RSSmartListEngine.key(section.name ?? defaultCategoryName)
        return existingKeys[cat]?.contains(RSSmartListEngine.key(item.name)) ?? false
    }

    private func counts() -> (included: Int, existing: Int) {
        var inc = 0
        var ex = 0
        for s in result.sections {
            for it in s.items where it.included {
                inc += 1
                if exists(it, in: s) { ex += 1 }
            }
        }
        return (inc, ex)
    }

    // MARK: Stats + bottom bar

    private func refreshStats() {
        let items = result.items
        let inc = items.filter { $0.included }.count

        let count = NSMutableAttributedString(string: "\(inc)", attributes: [
            .font: CODDS.rounded(28, .heavy), .foregroundColor: CODDS.accent])
        count.append(NSAttributedString(string: "  of \(items.count) item\(items.count == 1 ? "" : "s") selected", attributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: CODDS.textSecond]))
        statsCountLabel.attributedText = count

        var bits: [String] = []
        let cats = result.sections.filter { $0.name != nil }.count
        let values = items.filter { !$0.value.isEmpty }.count
        let notes = items.filter { !$0.note.isEmpty }.count
        let done = items.filter { $0.isChecked }.count
        let dups = items.filter { $0.isDuplicate }.count
        if cats > 0 { bits.append("\(cats) categor\(cats == 1 ? "y" : "ies")") }
        if values > 0 { bits.append("\(values) value\(values == 1 ? "" : "s")") }
        if notes > 0 { bits.append("\(notes) note\(notes == 1 ? "" : "s")") }
        if done > 0 { bits.append("\(done) done") }
        if dups > 0 { bits.append("\(dups) duplicate\(dups == 1 ? "" : "s")") }
        if result.ignoredCount > 0 { bits.append("\(result.ignoredCount) line\(result.ignoredCount == 1 ? "" : "s") skipped") }
        statsDetailLabel.text = bits.isEmpty ? "Plain list detected" : bits.joined(separator: " · ")
    }

    private func pasteSummary() -> String {
        let items = result.items
        var bits = ["\(items.count) item\(items.count == 1 ? "" : "s")"]
        let cats = result.sections.filter { $0.name != nil }.count
        if cats > 0 { bits.append("\(cats) categor\(cats == 1 ? "y" : "ies")") }
        if options.advanced {
            let v = items.filter { !$0.value.isEmpty }.count
            let n = items.filter { !$0.note.isEmpty }.count
            if v > 0 { bits.append("\(v) value\(v == 1 ? "" : "s")") }
            if n > 0 { bits.append("\(n) note\(n == 1 ? "" : "s")") }
        }
        return bits.joined(separator: " · ")
    }

    private func updateBottomBar() {
        let total = result.items.count
        let textEmpty = (textView.text ?? "").isEmpty
        tabControl.setTitle(total > 0 ? "Preview · \(total)" : "Preview", forSegmentAt: 1)

        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = CODDS.accent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .medium
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 6
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            return out
        }
        let sym = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)

        switch currentTab {
        case .paste:
            if textEmpty {
                cfg.title = "Paste"
                cfg.image = UIImage(systemName: "doc.on.clipboard", withConfiguration: sym)
                primaryButton.isEnabled = UIPasteboard.general.hasStrings
                bottomStatsLabel.text = "Paste, type, scan or open a list to begin"
            } else {
                cfg.title = total > 0 ? "Preview \(total)" : "Preview"
                cfg.image = UIImage(systemName: "arrow.right", withConfiguration: sym)
                primaryButton.isEnabled = total > 0
                bottomStatsLabel.text = total > 0 ? pasteSummary() : "No items detected yet"
            }
        case .preview:
            let c = counts()
            let n = destinationIsNew ? c.included : c.included - (duplicatePolicy == .skip ? c.existing : 0)
            cfg.title = n > 0 ? "Import \(n)" : "Nothing to Import"
            cfg.image = UIImage(systemName: "square.and.arrow.down", withConfiguration: sym)
            primaryButton.isEnabled = n > 0
            if destinationIsNew {
                let raw = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
                bottomStatsLabel.text = "New list “\(raw.isEmpty ? suggestedListName : raw)”"
            } else if lists.indices.contains(mergeListIndex) {
                var text = "Into “\(lists[mergeListIndex].name)”"
                if c.existing > 0 { text += " · \(c.existing) exist → \(duplicatePolicy.verb)" }
                bottomStatsLabel.text = text
            }
        }
        primaryButton.configuration = cfg
    }

    // MARK: Import

    private func performImport() {
        view.endEditing(true)
        guard counts().included > 0 else {
            flash("Nothing selected to import")
            return
        }
        let destination: RSImportDestination
        if destinationIsNew {
            let raw = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
            destination = .newList(name: RSImportApplier.uniqueListName(raw.isEmpty ? suggestedListName : raw, in: lists))
        } else {
            guard lists.indices.contains(mergeListIndex) else { return }
            destination = .merge(listIndex: mergeListIndex)
        }
        let plan = RSImportPlan(destination: destination, defaultCategory: defaultCategoryName, policy: duplicatePolicy)
        let outcome = RSImportApplier.apply(result.sections, to: lists, plan: plan)
        guard outcome.added + outcome.updated > 0 else {
            flash("Everything already exists — nothing changed")
            return
        }
        RSImportUndoStore.save(lists: lists, activeIndex: activeIndex, summary: outcome.summary)
        didImport = true
        clearDraft()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCommit(outcome.lists, outcome.activeIndex, outcome.summary)
        dismiss(animated: true)
    }

    // MARK: Preview editing

    private func mutateItem(at ip: IndexPath, _ change: (inout RSImportItem) -> Void) {
        guard result.sections.indices.contains(ip.section),
              result.sections[ip.section].items.indices.contains(ip.row) else { return }
        change(&result.sections[ip.section].items[ip.row])
        previewEdited = true
        tableView.reloadRows(at: [ip], with: .none)
        refreshStats()
        updateBottomBar()
    }

    private func bulk(_ change: (inout RSImportItem) -> Void) {
        for s in result.sections.indices {
            for i in result.sections[s].items.indices { change(&result.sections[s].items[i]) }
        }
        previewEdited = true
        tableView.reloadData()
        refreshStats()
        updateBottomBar()
    }

    private func sortSections() {
        for s in result.sections.indices {
            result.sections[s].items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        previewEdited = true
        tableView.reloadData()
    }

    private func structureChanged() {
        result.sections.removeAll { $0.items.isEmpty }
        previewEdited = true
        tableView.reloadData()
        refreshDestinationUI()
    }

    private func removeItem(at ip: IndexPath) {
        guard result.sections.indices.contains(ip.section),
              result.sections[ip.section].items.indices.contains(ip.row) else { return }
        result.sections[ip.section].items.remove(at: ip.row)
        structureChanged()
    }

    private func moveItem(at ip: IndexPath, toSection target: Int) {
        guard target != ip.section,
              result.sections.indices.contains(target),
              result.sections.indices.contains(ip.section),
              result.sections[ip.section].items.indices.contains(ip.row) else { return }
        let item = result.sections[ip.section].items.remove(at: ip.row)
        result.sections[target].items.append(item)
        structureChanged()
    }

    private func mergeWithPrevious(at ip: IndexPath) {
        guard ip.row > 0,
              result.sections.indices.contains(ip.section),
              result.sections[ip.section].items.indices.contains(ip.row) else { return }
        let item = result.sections[ip.section].items.remove(at: ip.row)
        var prev = result.sections[ip.section].items[ip.row - 1]
        prev.name = RSSmartListEngine.collapse(prev.name + " " + item.name)
        let extra = item.combinedValue
        if !extra.isEmpty { prev.note = prev.note.isEmpty ? extra : prev.note + "\n" + extra }
        result.sections[ip.section].items[ip.row - 1] = prev
        structureChanged()
    }

    private func swapNameValue(at ip: IndexPath) {
        mutateItem(at: ip) { it in
            let v = it.combinedValue
            guard !v.isEmpty else { return }
            let oldName = it.name
            it.name = RSSmartListEngine.collapse(v)
            it.value = RSSmartListEngine.isNoteLike(oldName) ? "" : oldName
            it.note = RSSmartListEngine.isNoteLike(oldName) ? oldName : ""
        }
    }

    private func editItem(at ip: IndexPath) {
        guard result.sections.indices.contains(ip.section),
              result.sections[ip.section].items.indices.contains(ip.row) else { return }
        let item = result.sections[ip.section].items[ip.row]
        RSCodPopupHelper.showEditItem(on: self, name: item.name, value: item.combinedValue) { [weak self] name, value in
            self?.mutateItem(at: ip) { it in
                it.name = name
                if RSSmartListEngine.isNoteLike(value) {
                    it.value = ""
                    it.note = value
                } else {
                    it.value = value
                    it.note = ""
                }
            }
        }
    }

    @objc private func renameSectionTapped(_ sender: UIButton) {
        let s = sender.tag
        guard result.sections.indices.contains(s) else { return }
        guard let current = result.sections[s].name else {
            if destinationIsNew { promptDefaultCategory() } else { flash("Pick the category from “Items Without a Header Go To”") }
            return
        }
        prompt(title: "Rename Category", message: nil, text: current, placeholder: "Category name") { [weak self] name in
            guard let self, self.result.sections.indices.contains(s) else { return }
            self.result.sections[s].name = name
            self.previewEdited = true
            self.tableView.reloadData()
            self.refreshDestinationUI()
        }
    }

    private func copyAsText() {
        var out: [String] = []
        for s in result.sections {
            if let n = s.name {
                if !out.isEmpty { out.append("") }
                out.append("# \(n)")
            }
            for it in s.items where it.included {
                var line = "- " + (it.isChecked ? "[x] " : "") + it.name
                if !it.value.isEmpty { line += ": " + it.value }
                out.append(line)
                for n in it.note.components(separatedBy: "\n") where !n.isEmpty { out.append("  " + n) }
            }
        }
        UIPasteboard.general.string = out.joined(separator: "\n")
        flash("Cleaned list copied")
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int { result.sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        result.sections.indices.contains(section) ? result.sections[section].items.count : 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: RSImportPreviewCell.reuseID, for: indexPath) as! RSImportPreviewCell
        let section = result.sections[indexPath.section]
        let item = section.items[indexPath.row]
        cell.configure(with: item, exists: exists(item, in: section), policy: destinationIsNew ? nil : duplicatePolicy)
        cell.onToggleCheck = { [weak self, weak cell] in
            guard let self, let cell, let ip = self.tableView.indexPath(for: cell) else { return }
            self.mutateItem(at: ip) { $0.isChecked.toggle() }
        }
        return cell
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard result.sections.indices.contains(section) else { return nil }
        let s = result.sections[section]
        let container = UIView()

        let icon = UIImageView(image: UIImage(systemName: s.name == nil ? "tray" : "folder.fill",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        icon.tintColor = s.name == nil ? CODDS.textMuted : CODDS.cod

        let label = UILabel()
        label.text = (s.name ?? "No header → \(defaultCategoryName)").uppercased()
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = CODDS.textMuted
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let count = RSImportPaddedLabel()
        count.insets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        count.text = "\(s.items.count)"
        count.font = .systemFont(ofSize: 10, weight: .bold)
        count.textColor = CODDS.accent
        count.backgroundColor = CODDS.accentDim
        count.layer.cornerRadius = 7
        count.clipsToBounds = true

        let edit = UIButton(type: .system)
        edit.setImage(UIImage(systemName: "pencil",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
        edit.tintColor = CODDS.accent
        edit.backgroundColor = CODDS.accentDim
        edit.layer.cornerRadius = 8
        edit.tag = section
        edit.addTarget(self, action: #selector(renameSectionTapped(_:)), for: .touchUpInside)

        [icon, label, count, edit].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview($0)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            count.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            count.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            count.trailingAnchor.constraint(lessThanOrEqualTo: edit.leadingAnchor, constant: -8),
            edit.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            edit.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            edit.widthAnchor.constraint(equalToConstant: 28),
            edit.heightAnchor.constraint(equalToConstant: 28),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 40 }
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 6 }
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { UIView() }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        editItem(at: indexPath)
    }

    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard result.sections.indices.contains(indexPath.section),
              result.sections[indexPath.section].items.indices.contains(indexPath.row) else { return nil }
        let item = result.sections[indexPath.section].items[indexPath.row]
        let toggle = UIContextualAction(style: .normal, title: item.included ? "Exclude" : "Include") { [weak self] _, _, done in
            self?.mutateItem(at: indexPath) { $0.included.toggle() }
            done(true)
        }
        toggle.image = UIImage(systemName: item.included ? "eye.slash" : "eye")
        toggle.backgroundColor = item.included ? CODDS.textMuted : CODDS.success
        return UISwipeActionsConfiguration(actions: [toggle])
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: nil) { [weak self] _, _, done in
            self?.removeItem(at: indexPath)
            done(true)
        }
        delete.image = UIImage(systemName: "trash.fill")
        delete.backgroundColor = CODDS.danger

        let swap = UIContextualAction(style: .normal, title: nil) { [weak self] _, _, done in
            self?.swapNameValue(at: indexPath)
            done(true)
        }
        swap.image = UIImage(systemName: "arrow.left.arrow.right")
        swap.backgroundColor = CODDS.blue
        return UISwipeActionsConfiguration(actions: [delete, swap])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard result.sections.indices.contains(indexPath.section),
              result.sections[indexPath.section].items.indices.contains(indexPath.row) else { return nil }
        let item = result.sections[indexPath.section].items[indexPath.row]
        let ip = indexPath
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []
            actions.append(UIAction(title: "Edit…", image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.editItem(at: ip)
            })
            actions.append(UIAction(title: item.isChecked ? "Mark Not Done" : "Mark Done",
                                    image: UIImage(systemName: item.isChecked ? "circle" : "checkmark.circle")) { [weak self] _ in
                self?.mutateItem(at: ip) { $0.isChecked.toggle() }
            })
            if !item.combinedValue.isEmpty {
                actions.append(UIAction(title: "Swap Name ↔ Value", image: UIImage(systemName: "arrow.left.arrow.right")) { [weak self] _ in
                    self?.swapNameValue(at: ip)
                })
                actions.append(UIAction(title: "Merge Value into Name", image: UIImage(systemName: "arrow.triangle.merge")) { [weak self] _ in
                    self?.mutateItem(at: ip) { it in
                        it.name = RSSmartListEngine.collapse(it.name + " " + it.combinedValue)
                        it.value = ""
                        it.note = ""
                    }
                })
            }
            if ip.row > 0 {
                actions.append(UIAction(title: "Join with Item Above", image: UIImage(systemName: "arrow.up.to.line")) { [weak self] _ in
                    self?.mergeWithPrevious(at: ip)
                })
            }
            actions.append(self.makeMoveMenu(for: ip))
            actions.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: item.included ? "Exclude" : "Include",
                         image: UIImage(systemName: item.included ? "eye.slash" : "eye")) { [weak self] _ in
                    self?.mutateItem(at: ip) { $0.included.toggle() }
                },
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.removeItem(at: ip)
                },
            ]))
            return UIMenu(title: item.name, children: actions)
        }
    }

    private func makeMoveMenu(for ip: IndexPath) -> UIMenu {
        var children: [UIMenuElement] = []
        for (i, s) in result.sections.enumerated() where i != ip.section {
            children.append(UIAction(title: s.name ?? "No Header (\(defaultCategoryName))",
                                     image: UIImage(systemName: s.name == nil ? "tray" : "folder")) { [weak self] _ in
                self?.moveItem(at: ip, toSection: i)
            })
        }
        children.append(UIAction(title: "New Category…", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.prompt(title: "New Category", message: nil, text: "", placeholder: "Category name") { name in
                guard let self else { return }
                self.result.sections.append(RSImportSection(name: name, items: []))
                self.moveItem(at: ip, toSection: self.result.sections.count - 1)
            }
        })
        return UIMenu(title: "Move to", image: UIImage(systemName: "folder"), children: children)
    }

    // MARK: Helpers

    private func prompt(title: String, message: String?, text: String, placeholder: String,
                        completion: @escaping (String) -> Void) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addTextField { tf in
            tf.text = text
            tf.placeholder = placeholder
            tf.autocapitalizationType = .words
            tf.clearButtonMode = .whileEditing
            tf.tintColor = CODDS.accent
        }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Save", style: .default) { [weak a] _ in
            let v = (a?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return }
            completion(v)
        })
        present(a, animated: true)
    }

    private func flash(_ message: String) {
        guard isViewLoaded, view.window != nil else { return }
        let l = RSImportPaddedLabel()
        l.insets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        l.text = message
        l.font = .systemFont(ofSize: 13, weight: .semibold)
        l.textColor = CODDS.textPrimary
        l.backgroundColor = CODDS.bgElevated
        l.layer.cornerRadius = 12
        l.layer.borderWidth = 1
        l.layer.borderColor = CODDS.border.cgColor
        l.clipsToBounds = true
        l.numberOfLines = 2
        l.textAlignment = .center
        l.alpha = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(l)
        NSLayoutConstraint.activate([
            l.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            l.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -12),
            l.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
        UIView.animate(withDuration: 0.2) {
            l.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 1.8, options: []) {
                l.alpha = 0
            } completion: { _ in
                l.removeFromSuperview()
            }
        }
    }

    // MARK: Example

    private static let exampleText = """
    # Groceries
    - Milk x2
    - Eggs: 12
    - [x] Bread
    - Coffee beans — the dark roast from the corner shop
      - ask if they have the 1 kg bag
    - Olive oil $8.50

    ## Multiplayer Setup
    • Sensitivity 7
    • ADS Sensitivity = 5
    • Target Assist: On
    • Aim Response Curve ...... Dynamic

    WEEKEND
    1. Call mom (Friday dinner)
    2. Fix the bike !!!
    3. Book the dentist // before the 15th
    4. Return the library books that have been
    sitting on the shelf since summer
    """
}

// MARK: - Preview Cell

fileprivate final class RSImportPreviewCell: UITableViewCell {
    static let reuseID = "RSImportPreviewCell"
    var onToggleCheck: (() -> Void)?

    private let checkButton = UIButton(type: .custom)
    private let nameLabel = UILabel()
    private let valueLabel = RSImportPaddedLabel()
    private let badgeLabel = RSImportPaddedLabel()
    private let noteLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = CODDS.groupFill
        let sel = UIView()
        sel.backgroundColor = UIColor(white: 1, alpha: 0.09)
        selectedBackgroundView = sel

        checkButton.addTarget(self, action: #selector(checkTapped), for: .touchUpInside)

        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = CODDS.textPrimary
        nameLabel.numberOfLines = 2
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        valueLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        valueLabel.textColor = CODDS.accent
        valueLabel.backgroundColor = CODDS.accentDim
        valueLabel.layer.cornerRadius = 7
        valueLabel.layer.borderWidth = 1
        valueLabel.layer.borderColor = CODDS.accentBorder.cgColor
        valueLabel.clipsToBounds = true
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        badgeLabel.insets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        badgeLabel.font = .systemFont(ofSize: 9.5, weight: .heavy)
        badgeLabel.layer.cornerRadius = 5
        badgeLabel.clipsToBounds = true
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        noteLabel.font = .italicSystemFont(ofSize: 13)
        noteLabel.textColor = CODDS.blue
        noteLabel.numberOfLines = 2

        let topRow = UIStackView(arrangedSubviews: [nameLabel, valueLabel, badgeLabel])
        topRow.axis = .horizontal
        topRow.spacing = 8
        topRow.alignment = .center
        let textStack = UIStackView(arrangedSubviews: [topRow, noteLabel])
        textStack.axis = .vertical
        textStack.spacing = 3

        [checkButton, textStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        NSLayoutConstraint.activate([
            checkButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            checkButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkButton.widthAnchor.constraint(equalToConstant: 30),
            checkButton.heightAnchor.constraint(equalToConstant: 30),
            textStack.leadingAnchor.constraint(equalTo: checkButton.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -11),
            valueLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 150),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggleCheck = nil
    }

    func configure(with item: RSImportItem, exists: Bool, policy: RSImportDuplicatePolicy?) {
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: item.isChecked ? .medium : .light)
        checkButton.setImage(UIImage(systemName: item.isChecked ? "checkmark.circle.fill" : "circle",
                                     withConfiguration: cfg), for: .normal)
        checkButton.tintColor = item.isChecked ? CODDS.accent : CODDS.textMuted

        if item.isChecked {
            nameLabel.attributedText = NSAttributedString(string: item.name, attributes: [
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: CODDS.textMuted,
                .foregroundColor: CODDS.textMuted,
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
            ])
        } else {
            nameLabel.attributedText = nil
            nameLabel.text = item.name
            nameLabel.textColor = CODDS.textPrimary
            nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        }

        valueLabel.text = item.value
        valueLabel.isHidden = item.value.isEmpty
        noteLabel.text = item.note
        noteLabel.isHidden = item.note.isEmpty

        let willSkip = exists && policy == .skip
        var badge: (String, UIColor)? = nil
        if !item.included {
            badge = ("OFF", CODDS.textMuted)
        } else if exists, let p = policy {
            switch p {
            case .skip:     badge = ("EXISTS", CODDS.textMuted)
            case .update:   badge = ("UPDATE", CODDS.cod)
            case .keepBoth: badge = ("COPY", CODDS.cod)
            }
        } else if item.isDuplicate {
            badge = ("DUP", CODDS.danger)
        }
        if let b = badge {
            badgeLabel.isHidden = false
            badgeLabel.text = b.0
            badgeLabel.textColor = b.1
            badgeLabel.backgroundColor = b.1.withAlphaComponent(0.14)
        } else {
            badgeLabel.isHidden = true
        }
        contentView.alpha = (item.included && !willSkip) ? 1 : 0.42
    }

    @objc private func checkTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onToggleCheck?()
    }
}

// MARK: - Formatting Guide

fileprivate final class RSImportGuideViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Formatting Guide"
        view.backgroundColor = CODDS.bgCard

        let ap = UINavigationBarAppearance()
        ap.configureWithOpaqueBackground()
        ap.backgroundColor = CODDS.bgCard
        ap.shadowColor = .clear
        ap.titleTextAttributes = [.foregroundColor: CODDS.textPrimary]
        navigationItem.standardAppearance = ap
        navigationItem.scrollEdgeAppearance = ap
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationController?.navigationBar.tintColor = CODDS.accent

        let tv = UITextView()
        tv.isEditable = false
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 14, bottom: 32, right: 14)
        tv.attributedText = Self.content()
        tv.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private static func content() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.paragraphSpacing = 6
        let h: [NSAttributedString.Key: Any] = [.font: CODDS.rounded(16, .bold), .foregroundColor: CODDS.cod, .paragraphStyle: para]
        let b: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: CODDS.textSecond, .paragraphStyle: para]
        let code: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                                                   .foregroundColor: CODDS.accent, .paragraphStyle: para]

        func section(_ title: String, _ body: String, _ sample: String) {
            out.append(NSAttributedString(string: title + "\n", attributes: h))
            out.append(NSAttributedString(string: body + "\n", attributes: b))
            out.append(NSAttributedString(string: sample + "\n\n", attributes: code))
        }

        section("Where items end (Smart)",
                "New bullets, numbers and checkboxes start items. Wrapped lines are joined back (lowercase start, hyphen break, open bracket, trailing “and/,”, hard-wrapped text). Blank lines always end an item. Inline “•” bullets and “1) 2) 3)” runs on one line are split. One long comma line becomes items.",
                "milk • eggs • bread\n1) call 2) email 3) book\napples, pears, plums, figs")
        section("Bullets & numbers",
                "All are stripped automatically, including Arabic numerals.",
                "- * + • ◦ ▪ → > – —   1.  1)  (1)  a)  ii.  ١.")
        section("Done marks",
                "Imported as checked (toggle “Done Marks” to ignore).",
                "[x] Bread   ☑ Bread   ✅ Bread\n~~Bread~~   Bread ✓   Bread (done)")
        section("Headers → categories",
                "Each header opens a category; items before the first header go to the default category you pick.",
                "# Groceries   Groceries:   **Groceries**\n=== Groceries ===   [Groceries]   GROCERIES")
        section("Values & notes (Advanced)",
                "The part after a separator becomes the item’s value (short) or note (long). Indented lines under an item become its note.",
                "Eggs: 12   ADS = 5   Wi-Fi - 1234\nFOV → 105   Mode | Ranked   Curve .... Dynamic\nCall mom (Friday)   Sensitivity 7   Milk x2\n2x Eggs   Coffee $4.50   Target Assist On\nBook dentist // before the 15th\nFix the bike !!!  → value High")
        section("Preview tools",
                "Tap a row to edit. Swipe right to exclude, left to delete or swap. Long-press to swap name/value, merge the value into the name, join with the item above, or move to another category.",
                "Merge into List → Skip / Update / Keep Both")
        return out
    }
}

// MARK: - Small views

fileprivate final class RSImportPaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8) {
        didSet { invalidateIntrinsicContentSize() }
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let r = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: numberOfLines)
        return r.inset(by: UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right))
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }
}

/// Lets touches fall through to the text view except on buttons.
fileprivate final class RSImportPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        var v: UIView? = hit
        while let cur = v, cur !== self {
            if cur is UIControl { return hit }
            v = cur.superview
        }
        return nil
    }
}

// MARK: - Host integration (RSCodViewController)

extension RSCodViewController {

    /// Adds the Smart Import button to the nav bar. Call once from viewDidLoad, after setupSync().
    func installSmartImportButton() {
        let item = UIBarButtonItem(image: UIImage(systemName: "text.badge.plus"), style: .plain,
                                   target: self, action: #selector(openSmartImport))
        item.accessibilityLabel = "Smart Import"
        var items = navigationItem.rightBarButtonItems ?? []
        items.append(item)
        navigationItem.rightBarButtonItems = items
    }

    @objc func openSmartImport() {
        let nav = RSCodSmartImportViewController.makeNavigationController(
            lists: lists, activeIndex: activeIndex
        ) { [weak self] newLists, newIndex, summary in
            guard let self else { return }
            self.lists = newLists
            self.activeIndex = newLists.isEmpty ? 0 : max(0, min(newIndex, newLists.count - 1))
            self.saveLists()
            self.updateListPill()
            self.tableView.reloadData()
            self.refreshEmpty()
            self.showToast(summary)
        }
        present(nav, animated: true)
    }
}
