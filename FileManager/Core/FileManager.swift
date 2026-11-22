//
//  FileManager.swift
//  Library tab: file model, kinds, store, view options.
//
//  The types are named Library* on purpose — a type called `FileManager`
//  would shadow Foundation's.
//
//  Split into: FileManager.swift (this), LibraryTile.swift (thumbs / tile / background),
//  LibraryFolderView.swift (root + folder screen), LibraryMovePicker.swift (move picker + bridges).
//

import SwiftUI
import QuickLook

// MARK: - Kind

enum LibraryKind {
    case folder, video, audio, subtitle, image, text, model, archive, other

    var icon: String {
        switch self {
        case .folder:   return "folder.fill"
        case .video:    return "play.rectangle.fill"
        case .audio:    return "waveform"
        case .subtitle: return "captions.bubble.fill"
        case .image:    return "photo.fill"
        case .text:     return "doc.text.fill"
        case .model:    return "cpu.fill"
        case .archive:  return "doc.zipper"
        case .other:    return "doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .folder, .other: return LibraryTheme.accentSoft
        case .video:          return Color(hex: 0xFFB65C)
        case .audio:          return Color(hex: 0xFF6F91)
        case .image:          return Color(hex: 0x3DDBB5)
        case .subtitle, .text: return Color(hex: 0xA78BFA)
        case .archive:        return Color(hex: 0xF2C94C)
        case .model:          return Color(hex: 0x5AD1FF)
        }
    }

    /// Icon tile background: the theme tile for folders, a soft wash of the kind colour otherwise.
    var tileFill: Color {
        (self == .folder || self == .other) ? LibraryTheme.tile : tint.opacity(0.16)
    }

    var rank: Int {
        switch self {
        case .folder: return 0
        case .video: return 1
        case .audio: return 2
        case .image: return 3
        case .subtitle: return 4
        case .text: return 5
        case .archive: return 6
        case .model: return 7
        case .other: return 8
        }
    }
}

// MARK: - Model

struct LibraryEntry: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modified: Date?

    var id: URL { url }
    var name: String { url.lastPathComponent }

    var kind: LibraryKind {
        if isDirectory { return .folder }
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mkv", "avi", "mov":      return .video
        case "mp3", "m4a", "flac", "wav", "aac":     return .audio
        case "srt", "vtt", "ass", "ssa", "lrc":      return .subtitle
        case "jpg", "jpeg", "png", "heic", "gif":    return .image
        case "txt", "md", "json", "log":             return .text
        case "gguf":                                 return .model
        case "zip":                                  return .archive
        default:                                     return .other
        }
    }

    var icon: String { style.symbol }

    /// Largest file the built-in editor will load (it reads the whole file into memory).
    static let maxEditableSize: Int64 = 5 * 1024 * 1024

    /// Plain-text files that open in the built-in editor (TextEditorViewController.swift)
    /// when tapped; everything else keeps using Quick Look.
    static let editableExtensions: Set<String> = [
        "txt", "md", "json", "log", "csv", "xml", "plist", "yml", "yaml", "toml", "ini", "conf",
        "srt", "vtt", "ass", "ssa", "lrc",
        "swift", "js", "ts", "css", "html", "py", "sh", "c", "h", "m", "cpp", "java", "gpc"
    ]

    /// Content-sniffed: true only when the file really decodes as UTF-8 text (any extension).
    var isEditableText: Bool {
        !isDirectory && LibraryFileDetector.info(for: url).isText
    }
}

extension LibraryEntry {
    /// Well-known folders get a fixed symbol + colour by name (first match wins), so the same kind
    /// of folder always looks the same. Any other folder follows the Accent Theme.
    private static let folderStyles: [(keys: [String], symbol: String, color: Color)] = [
        (["download"],                    "arrow.down.circle.fill",                  Color(hex: 0x3DDBB5)),
        (["lyric"],                       "quote.bubble.fill",                       Color(hex: 0xFF6F91)),
        (["music", "audio", "song"],      "music.note.list",                         Color(hex: 0xFF6F91)),
        (["export"],                      "square.and.arrow.up.fill",                Color(hex: 0xFFB65C)),
        (["github", "clone", "repo"],     "chevron.left.forwardslash.chevron.right", Color(hex: 0xA78BFA)),
        (["video", "movie", "watch"],     "play.rectangle.fill",                     Color(hex: 0xFFB65C)),
        (["photo", "image", "picture"],   "photo.on.rectangle.angled",               Color(hex: 0x3DDBB5)),
        (["model", "gguf"],               "cpu.fill",                                Color(hex: 0x5AD1FF)),
        (["backup", "archive"],           "archivebox.fill",                         Color(hex: 0xF2C94C))
    ]

    /// Mount list (Documents/Mount), a mounted folder, and a mounted folder that can't be reached.
    private static let mountListColor    = Color(hex: 0x6E9BFF)
    private static let mountColor        = Color(hex: 0x4FD1C5)
    private static let mountOfflineColor = Color(hex: 0x8E8E93)

    private static let codeExtensions: Set<String> = [
        "swift", "js", "ts", "css", "html", "py", "sh", "c", "h", "m", "cpp", "java", "gpc"
    ]

    /// Symbol + colour for this entry. `themed` = use the Accent Theme tile instead of a colour wash.
    fileprivate var style: (symbol: String, color: Color, themed: Bool) {
        switch kind {
        case .folder:
            // Mounted folders (Files app) come first, so a mount called "Movies" still looks mounted.
            if LibraryMounts.isListFolder(url) {
                return ("externaldrive.fill.badge.plus", Self.mountListColor, false)
            }
            if LibraryMounts.shared.isRoot(url) {
                return LibraryMounts.shared.isResolved(url)
                    ? ("externaldrive.connected.to.line.below.fill", Self.mountColor, false)
                    : ("externaldrive.badge.xmark", Self.mountOfflineColor, false)
            }
            let n = name.lowercased()
            if let m = Self.folderStyles.first(where: { f in f.keys.contains { n.contains($0) } }) {
                return (m.symbol, m.color, false)
            }
            return (kind.icon, LibraryTheme.accentSoft, true)
        case .text, .other:
            let ext = url.pathExtension.lowercased()
            if Self.codeExtensions.contains(ext) {
                return ("chevron.left.forwardslash.chevron.right", Color(hex: 0x5AD1FF), false)
            }
            if ext == "json" { return ("curlybraces", Color(hex: 0x5AD1FF), false) }
            return (kind.icon, kind.tint, kind == .other)
        default:
            return (kind.icon, kind.tint, false)
        }
    }

    var tint: Color { style.color }
    var tileFill: Color { style.themed ? LibraryTheme.tile : style.color.opacity(0.16) }

    /// Soft diagonal wash used behind the icon.
    var tileGradient: LinearGradient {
        let base = style.themed ? LibraryTheme.accent : style.color
        return LinearGradient(colors: [base.opacity(0.32), base.opacity(0.10)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Identifiable wrapper so `fullScreenCover(item:)` can present the editor for a file.
struct LibraryEditorTarget: Identifiable {
    let url: URL
    var query: String? = nil      // opens the editor already searching, at the first match
    var id: URL { url }
}

/// Presents NoteControllerView (the text editor) full-screen over the whole app,
/// including the floating tab bar, inside its own NavigationStack.
struct LibraryTextEditorCover: ViewModifier {
    @Binding var target: LibraryEditorTarget?
    var onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $target, onDismiss: onDismiss) { target in
            NavigationStack {
                NoteControllerView(fileURL: target.url, initialSearchQuery: target.query)
            }
            .preferredColorScheme(.dark)
            .tint(LibraryTheme.accent)
        }
    }
}

enum LibraryStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Documents/Cloud Music: where songs downloaded from Google Drive land. Created on demand.
    static var cloudMusic: URL {
        let dir = documents.appendingPathComponent("Cloud Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// "name.ext" -> "name 2.ext" -> "name 3.ext" … until free.
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func entries(in dir: URL) -> [LibraryEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return LibraryEntry(url: u,
                                isDirectory: v?.isDirectory ?? false,
                                size: Int64(v?.fileSize ?? 0),
                                modified: v?.contentModificationDate)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - View options

enum LibraryViewMode: String, Codable, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var title: String { self == .list ? "List" : "Grid" }
    var icon: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

enum LibrarySort: String, Codable, CaseIterable, Identifiable {
    case name, date, size, kind
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return "Name"
        case .date: return "Date Modified"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, folders, video, audio, images, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .folders: return "Folders"
        case .video: return "Video"
        case .audio: return "Audio"
        case .images: return "Images"
        case .other: return "Other"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.stack"
        case .folders: return "folder.fill"
        case .video: return "film"
        case .audio: return "music.note"
        case .images: return "photo"
        case .other: return "doc"
        }
    }

    func matches(_ e: LibraryEntry) -> Bool {
        switch self {
        case .all:     return true
        case .folders: return e.kind == .folder
        case .video:   return e.kind == .video
        case .audio:   return e.kind == .audio
        case .images:  return e.kind == .image
        case .other:   return ![.folder, .video, .audio, .image].contains(e.kind)
        }
    }
}
