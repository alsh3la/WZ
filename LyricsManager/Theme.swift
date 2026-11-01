//
//  Theme.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  LyricsCorrectorApp.swift
//  LyricsCorrector
//

import SwiftUI

// MARK: - Theme

enum Theme {
    static let bg = Color(red: 0.031, green: 0.031, blue: 0.043)
    static let bgGlow = Color(red: 0.09, green: 0.063, blue: 0.165)
    static let accent = Color(red: 0.627, green: 0.42, blue: 1.0)
    static let accentDim = Color(red: 0.42, green: 0.29, blue: 0.66)
    static let gold = Color(red: 0.831, green: 0.686, blue: 0.478)
    static let textDim = Color(red: 0.333, green: 0.314, blue: 0.416)
    static let textMid = Color(red: 0.541, green: 0.518, blue: 0.639)
    static let textBright = Color(red: 0.949, green: 0.933, blue: 0.988)
    static let danger = Color(red: 0.91, green: 0.455, blue: 0.54)
    static let cardBg = Color(red: 0.078, green: 0.063, blue: 0.125).opacity(0.7)
    static let border = Color(red: 0.627, green: 0.42, blue: 1.0).opacity(0.18)

    static let titleGradient = LinearGradient(
        colors: [textBright, gold],
        startPoint: .top,
        endPoint: .bottom
    )
    static let accentGradient = LinearGradient(
        colors: [accent, accentDim],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let goldGradient = LinearGradient(
        colors: [gold, Color(red: 0.639, green: 0.506, blue: 0.31)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let bgGradient = LinearGradient(
        colors: [bgGlow, bg],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Language

enum AppLanguage: String, CaseIterable {
    case ar
    case en

    var layoutDirection: LayoutDirection {
        self == .ar ? .rightToLeft : .leftToRight
    }

    /// Label shown on the toggle button — shows the language you'd switch TO.
    var toggleLabel: String {
        self == .ar ? "EN" : "AR"
    }
}

// MARK: - Workspace Switcher

/// Top-level workspace shown inside `LyricsCorrectorHostView` — lets the
/// Menu tab switch between the guided Corrector flow (Upload -> Player)
/// and the UIKit-based `LRCEditorViewController` ("Pro Editor Workspace").
enum AppWorkspace: String, CaseIterable, Identifiable {
    case corrector
    case proEditor

    var id: String { rawValue }

    var label: String {
        switch self {
        case .corrector: return "Corrector"
        case .proEditor: return "Pro Editor"
        }
    }

    /// Icon + label shown on the toggle button — describes the workspace
    /// you'd switch TO, same convention as `AppLanguage.toggleLabel`.
    var toggleIcon: String {
        self == .corrector ? "slider.horizontal.3" : "wand.and.stars"
    }
    var toggleLabel: String {
        self == .corrector ? "Pro Editor" : "Corrector"
    }
}

/// Capsule pill control — same visual language as the language toggle
/// (translucent card fill, violet border) — that flips between the
/// Corrector flow and the Pro Editor (`LRCEditorViewController`).
struct WorkspaceSwitcherButton: View {
    @Binding var workspace: AppWorkspace

    var body: some View {
        Button {
            workspace = workspace == .corrector ? .proEditor : .corrector
        } label: {
            HStack(spacing: 8) {
                Image(systemName: workspace.toggleIcon)
                Text(workspace.toggleLabel)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.textBright)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Theme.cardBg)
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            )
        }
    }
}

// MARK: - Localized Strings

enum L {
    static func t(_ key: String, _ lang: AppLanguage) -> String {
        table[key]?[lang] ?? key
    }

    private static let table: [String: [AppLanguage: String]] = [
        "kicker": [.ar: "LYRICS TIMESTAMP CORRECTOR", .en: "LYRICS TIMESTAMP CORRECTOR"],
        "upload_title": [.ar: "صحّح توقيت الكلمات", .en: "Fix Lyrics Timing"],
        "upload_subtitle": [.ar: "ارفع أي أغنية وصحّح توقيت كل سطر بنفسك", .en: "Upload any song and correct the timing of each line yourself"],
        "step1_title": [.ar: "١) اختر ملف الأغنية (MP3)", .en: "1) Choose the song file (MP3)"],
        "choose_file": [.ar: "اختيار ملف", .en: "Choose File"],
        "no_file_chosen": [.ar: "لم يتم اختيار ملف", .en: "No file selected"],
        "step2_title": [
            .ar: "٢) الصق الكلمات — سطر لكل جملة. إذا عندك توقيت جاهز (حتى لو غلط) اكتبه بالصيغة [mm:ss.xx] قبل كل سطر، وإذا ما عندك توقيت خله بدون قوس وراح أوزّعه تلقائياً على مدة الأغنية لحد ما تصححه",
            .en: "2) Paste the lyrics — one line per sentence. If you already have timestamps (even wrong ones), write them as [mm:ss.xx] before each line. Lines with no timestamp are spread automatically across the song until you correct them"
        ],
        "lyrics_placeholder": [
            .ar: "[00:12.30] السطر الأول\n[00:16.80] السطر الثاني\nالسطر الثالث بدون توقيت\n...",
            .en: "[00:12.30] First line\n[00:16.80] Second line\nThird line without a timestamp\n..."
        ],
        "title_placeholder": [.ar: "اسم الأغنية (اختياري)", .en: "Song title (optional)"],
        "artist_placeholder": [.ar: "الفنان (اختياري)", .en: "Artist (optional)"],
        "load_song": [.ar: "تحميل الأغنية", .en: "Load Song"],
        "error_copy_failed": [.ar: "فشل نسخ الملف: ", .en: "Failed to copy file: "],
        "error_choose_mp3": [.ar: "اختر ملف MP3 أولاً", .en: "Choose an MP3 file first"],
        "error_enter_lyrics": [.ar: "أدخل كلمات الأغنية أولاً", .en: "Enter the lyrics first"],

        "player_subtitle": [.ar: "صحّح التوقيت أثناء الاستماع", .en: "Correct the timing while listening"],
        "mode_listen": [.ar: "استماع", .en: "Listen"],
        "mode_capture": [.ar: "تسجيل التوقيت", .en: "Capture Timing"],
        "mode_new_song": [.ar: "أغنية جديدة", .en: "New Song"],
        "next_line": [.ar: "السطر التالي", .en: "Next Line"],
        "all_done": [.ar: "تم الانتهاء من كل الأسطر ✓", .en: "All lines completed ✓"],
        "current_time_label": [.ar: "الوقت الحالي: ", .en: "Current time: "],
        "estimated_time_label": [.ar: "وقت تقديري: ", .en: "Estimated time: "],
        "mark_now": [.ar: "تسجيل الوقت الآن (Mark)", .en: "Mark Time Now"],
        "undo_last": [.ar: "تراجع عن آخر سطر", .en: "Undo Last Mark"],
        "reset_all": [.ar: "إعادة الكل", .en: "Reset All"],
        "export_lrc": [.ar: "تصدير LRC", .en: "Export LRC"],
        "tag_original": [.ar: " (أصلي)", .en: " (original)"],
        "tag_estimated": [.ar: " (تقديري)", .en: " (estimated)"],
        "reset_alert_title": [.ar: "إعادة تعيين", .en: "Reset"],
        "cancel": [.ar: "إلغاء", .en: "Cancel"],
        "reset_alert_message": [.ar: "إعادة تعيين كل التوقيتات المسجلة؟", .en: "Reset all captured timings?"],

        "section_file": [.ar: "ملف الأغنية", .en: "Song file"],
        "section_lyrics": [.ar: "الكلمات", .en: "Lyrics"],
        "section_details": [.ar: "التفاصيل", .en: "Details"],
        "paste": [.ar: "لصق", .en: "Paste"],
        "clear": [.ar: "مسح", .en: "Clear"],
        "detected_lines": [.ar: "%d سطر · %d بتوقيت", .en: "%d lines · %d timestamped"],
        "timestamp_formats": [
            .ar: "يتعرف على أي صيغة توقيت: [01:23.45] [1:23] [01: 23] [1:1.5] [01:23:45] (1:23) 01:23.456 [00:01:23.45] وحتى الأرقام العربية",
            .en: "Any timestamp format works: [01:23.45] [1:23] [01: 23] [1:1.5] [01:23:45] (1:23) 01:23.456 [00:01:23.45], even Arabic digits"
        ],
        "internal_storage": [.ar: "التخزين الداخلي", .en: "Internal Storage"],
        "internal_storage_sub": [.ar: "اختر أغنية من مكتبة التطبيق", .en: "Pick a song from the app's Library"],
        "up_one_level": [.ar: "مجلد أعلى", .en: "Up one level"],
        "no_audio_here": [.ar: "لا توجد ملفات صوتية هنا", .en: "No audio files here"],
        "fix_timestamps": [.ar: "توحيد التوقيت", .en: "Fix Timestamps"],
        "convert": [.ar: "تحويل", .en: "Convert"],
        "converted_n": [.ar: "تم تحويل %d سطر إلى %@", .en: "Converted %d lines to %@"],
        "fixed_n": [.ar: "تم توحيد %d سطر إلى صيغة LRC", .en: "Standardized %d lines to LRC format"],
        "nothing_to_fix": [.ar: "كل التوقيتات بصيغة LRC أصلاً", .en: "Timestamps are already standard LRC"],
        "eyebrow_corrector": [.ar: "LYRICS · CORRECTOR", .en: "LYRICS · CORRECTOR"],

        "status_idle": [.ar: "اضغط تشغيل للبدء", .en: "Tap play to start"],
        "status_ready": [.ar: "جاهز للتشغيل", .en: "Ready to play"],
        "status_failed": [.ar: "تعذّر تحميل ملف الصوت", .en: "Couldn't load the audio file"],
        "status_paused": [.ar: "متوقف", .en: "Paused"],
        "status_playing": [.ar: "يعزف الآن", .en: "Now playing"],

        "embed_in_song": [.ar: "تضمين الكلمات في الأغنية", .en: "Embed Lyrics in Song"],
        "embedded_ok": [.ar: "تم تضمين الكلمات في الملف ✓", .en: "Lyrics embedded in the file ✓"],
        "embedded_copy": [.ar: "تم التضمين — نسخة في Library ‹ LyricsExports", .en: "Embedded — copy saved in Library › LyricsExports"],
        "embedded_sidecar": [.ar: "تم حفظ ملف .lrc بجانب الأغنية", .en: "Saved a .lrc file next to the song"],
        "embed_failed": [.ar: "تعذّر التضمين: ", .en: "Couldn't embed: "],
        "load_embedded": [.ar: "تحميل من الأغنية", .en: "Load from Song"],
        "embedded_loaded": [.ar: "تم تحميل الكلمات من الأغنية ✓", .en: "Loaded lyrics from the song ✓"],
        "no_embedded": [.ar: "لا توجد كلمات مضمّنة في هذه الأغنية", .en: "No embedded lyrics found in this song"],
    ]
}

// MARK: - Models

struct LyricLine: Identifiable {
    let id = UUID()
    var time: TimeInterval?
    var text: String
    var hasOriginalTime: Bool
    var capturedTime: TimeInterval?
    var isInstrumental: Bool = false
}

enum PlayerMode {
    case listening
    case capturing
}

// MARK: - Timestamp styles

/// Output format for timestamps when converting / exporting.
enum TimestampStyle: String, CaseIterable, Identifiable {
    case seconds, centiseconds, milliseconds

    var id: String { rawValue }

    /// Shown in the Convert menu, e.g. "[mm:ss.xx]".
    var example: String {
        switch self {
        case .seconds:      return "[mm:ss]"
        case .centiseconds: return "[mm:ss.xx]"
        case .milliseconds: return "[mm:ss.xxx]"
        }
    }
}

// MARK: - Parsing & Export

enum LyricsParser {
    // MARK: Timestamp recognition
    //
    // Accepts, at the start of a line (several in a row are fine):
    //   [01:23.45]  [1:23]  [01:23]  [01:23:45]  [00:01:23.45]  [01:23,456]
    //   (01:23)  {01:23}  <01:23.45>  and a bare  01:23.45 text
    // plus Arabic-Indic / fullwidth digits and punctuation. Inline word tags such as
    // <01:23.45> are dropped from the text, LRC info tags ([ti:], [ar:], [by:]...) are skipped,
    // and [offset:ms] is applied.

    private static let stampBody = #"\d{1,3}(?::\d{1,3}){1,2}(?:[.,]\d{1,3})?"#
    /// Bracketed stamps also tolerate stray spaces: [01: 23]  [1 :23 . 5]  (the bare form stays strict
    /// so a lyric line like "10: 5 reasons" isn't mistaken for a time).
    private static let stampBodyLoose = #"\d{1,3}(?:\s*:\s*\d{1,3}){1,2}(?:\s*[.,]\s*\d{1,3})?"#
    private static let bracketedStamp = try? NSRegularExpression(
        pattern: #"^[\[\(\{<]\s*("# + stampBodyLoose + #")\s*[\]\)\}>]"#)
    private static let bareStamp = try? NSRegularExpression(
        pattern: #"^("# + stampBody + #")(?=[\s\-–—|]|$)"#)
    private static let inlineStamp = try? NSRegularExpression(
        pattern: #"[<\[]\s*"# + stampBodyLoose + #"\s*[>\]]"#)
    private static let infoTag = try? NSRegularExpression(pattern: #"^\[\s*([A-Za-z#]+)\s*:(.*)\]\s*$"#)
    private static let infoKeys: Set<String> = ["ti", "ar", "al", "au", "by", "re", "ve", "length", "offset", "la", "tool", "#"]

    /// 1:1 character mapping (so offsets stay valid in the original line).
    private static func normalizeStampChars(_ s: String) -> String {
        String(s.map { ch -> Character in
            switch ch {
            case "：": return ":"
            case "．", "٫", "،": return "."
            case "［": return "["
            case "］": return "]"
            case "（": return "("
            case "）": return ")"
            default:
                if ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first?.value {
                    if (0x0660...0x0669).contains(u) { return Character(String(u - 0x0660)) }
                    if (0x06F0...0x06F9).contains(u) { return Character(String(u - 0x06F0)) }
                    if (0xFF10...0xFF19).contains(u) { return Character(String(u - 0xFF10)) }
                }
                return ch
            }
        })
    }

    /// "1:23", "01:23.45", "01:23:45" (min:sec:centi), "1:02:03" / "00:01:23.45" (hours).
    private static func seconds(from body: String) -> TimeInterval? {
        var main = body.filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
        var frac = ""
        if let dot = main.firstIndex(of: ".") {
            frac = String(main[main.index(after: dot)...])
            main = String(main[..<dot])
        }
        let parts = main.split(separator: ":").map(String.init)
        var h = 0.0, m = 0.0, s = 0.0
        if parts.count == 3 {
            let looksLikeHours = !frac.isEmpty
                || (parts[0].count == 1 && parts[1].count == 2 && parts[2].count == 2
                    && (Int(parts[1]) ?? 99) < 60 && (Int(parts[2]) ?? 99) < 60)
            if looksLikeHours {
                guard let a = Double(parts[0]), let b = Double(parts[1]), let c = Double(parts[2]) else { return nil }
                h = a; m = b; s = c
            } else {
                guard let a = Double(parts[0]), let b = Double(parts[1]) else { return nil }
                m = a; s = b; frac = parts[2]
            }
        } else if parts.count == 2 {
            guard let a = Double(parts[0]), let b = Double(parts[1]) else { return nil }
            m = a; s = b
        } else {
            return nil
        }
        let f = frac.isEmpty ? 0 : (Double("0." + frac) ?? 0)
        return h * 3600 + m * 60 + s + f
    }

    static func parse(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        var offset: TimeInterval = 0
        var hadMultipleStamps = false

        for rawLine in raw.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var norm = normalizeStampChars(line)
            var text = line

            // [ti:...] [ar:...] [offset:...] and friends
            if let re = infoTag,
               let m = re.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)),
               let kr = Range(m.range(at: 1), in: norm), let vr = Range(m.range(at: 2), in: norm),
               infoKeys.contains(norm[kr].lowercased()) {
                if norm[kr].lowercased() == "offset",
                   let ms = Double(norm[vr].trimmingCharacters(in: .whitespaces)) { offset = ms / 1000 }
                continue
            }

            // Leading timestamps (any number of them).
            var stamps: [TimeInterval] = []
            while true {
                let ns = norm as NSString
                let full = NSRange(location: 0, length: ns.length)
                var hit: (body: String, length: Int, bare: Bool)?
                if let re = bracketedStamp, let m = re.firstMatch(in: norm, range: full) {
                    hit = (ns.substring(with: m.range(at: 1)), m.range.length, false)
                } else if let re = bareStamp, let m = re.firstMatch(in: norm, range: full) {
                    hit = (ns.substring(with: m.range(at: 1)), m.range.length, true)
                }
                guard let hit, let t = seconds(from: hit.body) else { break }
                stamps.append(t)
                norm = String(norm.dropFirst(hit.length))
                text = String(text.dropFirst(hit.length))
                var lead = 0
                for ch in norm {
                    if ch == " " || ch == "\t" || (hit.bare && "-–—|".contains(ch)) { lead += 1 } else { break }
                }
                norm = String(norm.dropFirst(lead))
                text = String(text.dropFirst(lead))
            }

            // Inline word tags  <01:23.45>  are not lyrics.
            if let re = inlineStamp {
                let ranges = re.matches(in: norm, range: NSRange(location: 0, length: (norm as NSString).length)).map(\.range)
                var t = text as NSString
                for r in ranges.reversed() { t = t.replacingCharacters(in: r, with: "") as NSString }
                text = t as String
            }
            text = text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            if stamps.isEmpty {
                out.append(LyricLine(time: nil, text: text, hasOriginalTime: false))
            } else {
                if stamps.count > 1 { hadMultipleStamps = true }
                for t in stamps { out.append(LyricLine(time: t, text: text, hasOriginalTime: true)) }
            }
        }

        if offset != 0 {
            for i in out.indices where out[i].hasOriginalTime {
                out[i].time = max(0, (out[i].time ?? 0) - offset)
            }
        }
        // A repeated chorus written as [01:00][02:30] text expands out of order.
        if hadMultipleStamps, out.allSatisfy({ $0.time != nil }) {
            out = out.enumerated().sorted {
                ($0.element.time ?? 0, $0.offset) < ($1.element.time ?? 0, $1.offset)
            }.map(\.element)
        }
        return out
    }

    /// Rewrites every recognised timestamp (any bracket style, bare, h:m:s, comma / Arabic
    /// digits, stacked chorus stamps, [offset:]) into canonical LRC `[mm:ss.xx]`. Info tags
    /// ([ti:] [ar:] ...) are kept on top; [offset:] is applied and removed; lines without a
    /// timestamp are left as plain text. `changed` counts lines that differ from the input.
    static func normalize(_ raw: String, style: TimestampStyle = .centiseconds) -> (text: String, changed: Int) {
        let cleaned = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        let originals = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var header: [String] = []
        for line in originals {
            let norm = normalizeStampChars(line)
            if let re = infoTag,
               let m = re.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)),
               let kr = Range(m.range(at: 1), in: norm),
               infoKeys.contains(norm[kr].lowercased()), norm[kr].lowercased() != "offset" {
                header.append(line)
            }
        }

        let body = parse(cleaned).map { line -> String in
            line.hasOriginalTime ? fmtStamp(line.time ?? 0, style: style) + " " + line.text : line.text
        }
        let result = header + body
        let known = Set(originals)
        return (result.joined(separator: "\n"), result.filter { !known.contains($0) }.count)
    }

    static func distributeTimes(_ lines: inout [LyricLine], duration: TimeInterval) {
        let dur = duration > 0 ? duration : max(Double(lines.count) * 4, 30)
        var anchors: [(index: Int, time: TimeInterval)] = [(-1, 0)]
        for (i, line) in lines.enumerated() {
            if line.hasOriginalTime, let t = line.time {
                anchors.append((i, t))
            }
        }
        anchors.append((lines.count, dur))
        for a in 0..<(anchors.count - 1) {
            let start = anchors[a], end = anchors[a + 1]
            let gap = end.index - start.index - 1
            guard gap > 0 else { continue }
            for k in 1...gap {
                let idx = start.index + k
                if lines[idx].time == nil {
                    let frac = Double(k) / Double(gap + 1)
                    lines[idx].time = start.time + (end.time - start.time) * frac
                }
            }
        }
    }

    static func exportLRC(_ lines: [LyricLine], title: String) -> String {
        let header = "[ti:\(title)]\n[by:Grim]\n[re:LyricsCorrector]\n"
        let body = lines.map { line in
            let t = line.capturedTime ?? line.time ?? 0
            return fmtLRC(t) + " " + line.text
        }.joined(separator: "\n")
        return header + body
    }

    /// `[mm:ss]`, `[mm:ss.xx]` or `[mm:ss.xxx]`, rounded so seconds never read 60.
    static func fmtStamp(_ t: TimeInterval, style: TimestampStyle) -> String {
        switch style {
        case .seconds:
            let s = Int(max(0, t).rounded())
            return String(format: "[%02d:%02d]", s / 60, s % 60)
        case .centiseconds:
            return fmtLRC(t)
        case .milliseconds:
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "[%02d:%02d.%03d]", ms / 60000, (ms / 1000) % 60, ms % 1000)
        }
    }

    static func fmtLRC(_ t: TimeInterval) -> String {
        // Round to centiseconds first so 59.999s becomes [01:00.00], never [00:60.00].
        let cs = Int((max(0, t) * 100).rounded())
        return String(format: "[%02d:%02d.%02d]", cs / 6000, (cs / 100) % 60, cs % 100)
    }

    static func fmtTime(_ s: TimeInterval) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let m = Int(s) / 60
        let sec = Int(s) % 60
        return "\(m):\(String(format: "%02d", sec))"
    }
}
