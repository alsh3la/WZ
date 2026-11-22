//
//  ThunderRulePacks.swift
//  Built-in templates. Each returns a fresh rule (new id, manual trigger, "Current Folder" scope,
//  not yet run → first run is always a preview).
//

import Foundation

nonisolated struct ThunderRuleTemplate: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let make: @Sendable () -> ThunderRule

    static func == (a: ThunderRuleTemplate, b: ThunderRuleTemplate) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

nonisolated enum ThunderRulePacks {
    static let screenshotName: ThunderCondition = .any([
        .name(ThunderTextMatch(.contains, "Screenshot")),
        .name(ThunderTextMatch(.contains, "Screen Shot")),
        .name(ThunderTextMatch(.regex, "^(IMG|Simulator Screen Shot)[ _-].*\\.png$"))
    ])

    static let all: [ThunderRuleTemplate] = [
        ThunderRuleTemplate(id: "photos-by-date", title: "Photos by Year / Month",
                            detail: "Images into Photos/2025/03, by the date they were taken.",
                            symbol: "photo.on.rectangle.angled") {
            ThunderRule(name: "Photos by Year / Month", symbol: "photo.on.rectangle.angled",
                        condition: .all([.category(.images), .not(screenshotName)]),
                        actions: [.move(to: "Photos/{date:yyyy}/{date:MM}")])
        },
        ThunderRuleTemplate(id: "screenshots", title: "Screenshots",
                            detail: "Screenshots into Screenshots/2025-03.",
                            symbol: "camera.viewfinder") {
            ThunderRule(name: "Screenshots", symbol: "camera.viewfinder",
                        condition: .all([.category(.images), screenshotName]),
                        actions: [.move(to: "Screenshots/{date:yyyy-MM}")])
        },
        ThunderRuleTemplate(id: "downloads-cleanup", title: "Downloads Cleanup",
                            detail: "Files untouched for 30 days move to Archive/<month>.",
                            symbol: "arrow.down.circle") {
            ThunderRule(name: "Downloads Cleanup", symbol: "arrow.down.circle", recursive: false,
                        condition: .all([.age(.modified, .gt, 30), .not(.path(ThunderTextMatch(.prefix, "Archive/")))]),
                        actions: [.move(to: "Archive/{modified:yyyy-MM}")], conflict: .keepBoth)
        },
        ThunderRuleTemplate(id: "media-by-type", title: "Media by Type",
                            detail: "Images, Videos and Audio into their own folders.",
                            symbol: "square.stack.3d.up") {
            ThunderRule(name: "Media by Type", symbol: "square.stack.3d.up", recursive: false,
                        condition: .any([.category(.images), .category(.videos), .category(.audio)]),
                        actions: [.move(to: "{kind}")])
        },
        ThunderRuleTemplate(id: "documents-by-year", title: "Documents by Year",
                            detail: "PDFs and office files into Documents/2025.",
                            symbol: "doc.richtext") {
            ThunderRule(name: "Documents by Year", symbol: "doc.richtext",
                        condition: .category(.documents),
                        actions: [.move(to: "Documents/{modified:yyyy}")])
        },
        ThunderRuleTemplate(id: "music-by-artist", title: "Music by Artist / Album",
                            detail: "Songs into Music/Artist/Album from their tags.",
                            symbol: "music.note.list") {
            ThunderRule(name: "Music by Artist / Album", symbol: "music.note.list",
                        condition: .category(.audio),
                        actions: [.move(to: "Music/{artist}/{album}")])
        },
        ThunderRuleTemplate(id: "subtitles-next-to-video", title: "Subtitles Next to Video",
                            detail: "Moves .srt / .vtt / .ass next to the video with the same name.",
                            symbol: "captions.bubble") {
            ThunderRule(name: "Subtitles Next to Video", symbol: "captions.bubble",
                        condition: .category(.subtitles),
                        actions: [.moveBesideMatch(extensions: ["mkv", "mp4", "m4v", "mov", "avi"])],
                        conflict: .skip)
        },
        ThunderRuleTemplate(id: "code-and-text", title: "Code and Text Files",
                            detail: "Code into Code/<ext>, notes and logs into Text/<ext>.",
                            symbol: "chevron.left.forwardslash.chevron.right") {
            ThunderRule(name: "Code and Text Files", symbol: "chevron.left.forwardslash.chevron.right", recursive: false,
                        condition: .any([.category(.code), .category(.text)]),
                        actions: [.move(to: "{kind}/{ext}")])
        }
    ]

    static func template(_ id: String) -> ThunderRuleTemplate? { all.first { $0.id == id } }
}
