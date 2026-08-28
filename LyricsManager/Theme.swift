//
//  Theme.swift
//  Wz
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

        "status_idle": [.ar: "اضغط تشغيل للبدء", .en: "Tap play to start"],
        "status_ready": [.ar: "جاهز للتشغيل", .en: "Ready to play"],
        "status_failed": [.ar: "تعذّر تحميل ملف الصوت", .en: "Couldn't load the audio file"],
        "status_paused": [.ar: "متوقف", .en: "Paused"],
        "status_playing": [.ar: "يعزف الآن", .en: "Now playing"],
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

// MARK: - Parsing & Export

enum LyricsParser {
    static func parse(_ raw: String) -> [LyricLine] {
        let lines = raw.components(separatedBy: .newlines)
        let pattern = "^\\[(\\d+):(\\d+(?:\\.\\d+)?)\\]\\s*(.*)$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        return lines.compactMap { line -> LyricLine? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               let minR = Range(match.range(at: 1), in: trimmed),
               let secR = Range(match.range(at: 2), in: trimmed),
               let txtR = Range(match.range(at: 3), in: trimmed) {
                let minutes = Int(trimmed[minR]) ?? 0
                let seconds = Double(trimmed[secR]) ?? 0
                let t = TimeInterval(minutes) * 60 + seconds
                let txt = String(trimmed[txtR]).trimmingCharacters(in: .whitespaces)
                guard !txt.isEmpty else { return nil }
                return LyricLine(time: t, text: txt, hasOriginalTime: true)
            } else {
                return LyricLine(time: nil, text: trimmed, hasOriginalTime: false)
            }
        }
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
        let header = "[ti:\(title)]\n[by:LyricsCorrector]\n[re:LyricsCorrector]\n"
        let body = lines.map { line in
            let t = line.capturedTime ?? line.time ?? 0
            return fmtLRC(t) + " " + line.text
        }.joined(separator: "\n")
        return header + body
    }

    static func fmtLRC(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        let s = t - Double(m * 60)
        return String(format: "[%02d:%05.2f]", m, s)
    }

    static func fmtTime(_ s: TimeInterval) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let m = Int(s) / 60
        let sec = Int(s) % 60
        return "\(m):\(String(format: "%02d", sec))"
    }
}
