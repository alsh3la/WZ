//
//  LibraryFileType.swift
//  Grim
//
//  Created by rs on 17/11/2026.
//


//
//  LibraryFileType.swift
//  Grim
//
//  Smart file-type detection + type icons + the file action sheet.
//
//  • LibraryFileType.quick(url)        extension only, no disk IO (icons while scrolling)
//  • LibraryFileDetector.info(for:)    extension + content sniffing (UTF-8 check, magic numbers), cached
//    -> only files that really decode as text open in the editor.
//  • OrbitTypeIcon                     tabbed, flat-colour type icon (glyph in a darker shade)
//  • LibraryFileSheet                  View / Edit / Extract / Share / Upload / Move … sheet
//

import SwiftUI
import QuickLook

// MARK: - Type

nonisolated enum LibraryFileType: String, Sendable {
    case video, audio, image, subtitle, text, markdown, code, json, data, pdf, archive, app
    case document, spreadsheet, presentation, ebook, font, model, database, disk, binary

    var title: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .image: return "Image"
        case .subtitle: return "Subtitle"
        case .text: return "Text"
        case .markdown: return "Markdown"
        case .code: return "Code"
        case .json: return "JSON"
        case .data: return "Data"
        case .pdf: return "PDF"
        case .archive: return "Archive"
        case .app: return "App"
        case .document: return "Document"
        case .spreadsheet: return "Spreadsheet"
        case .presentation: return "Presentation"
        case .ebook: return "E-book"
        case .font: return "Font"
        case .model: return "ML Model"
        case .database: return "Database"
        case .disk: return "Disk Image"
        case .binary: return "File"
        }
    }

    var symbol: String {
        switch self {
        case .video: return "play.fill"
        case .audio: return "music.note"
        case .image: return "photo.fill"
        case .subtitle: return "captions.bubble.fill"
        case .text: return "text.alignleft"
        case .markdown: return "number"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .json: return "curlybraces"
        case .data: return "list.bullet.indent"
        case .pdf: return "doc.richtext.fill"
        case .archive: return "doc.zipper"
        case .app: return "apps.iphone"
        case .document: return "doc.text.fill"
        case .spreadsheet: return "tablecells.fill"
        case .presentation: return "rectangle.stack.fill"
        case .ebook: return "book.closed.fill"
        case .font: return "textformat"
        case .model: return "cpu.fill"
        case .database: return "cylinder.split.1x2.fill"
        case .disk: return "externaldrive.fill"
        case .binary: return "doc.fill"
        }
    }

    var color: Color {
        switch self {
        case .video: return Color(hex: 0xFFB65C)
        case .audio: return Color(hex: 0xFF6F91)
        case .image: return Color(hex: 0x3DDBB5)
        case .subtitle: return Color(hex: 0xC38BFA)
        case .text: return Color(hex: 0xA78BFA)
        case .markdown: return Color(hex: 0x9FA8FF)
        case .code, .json, .model: return Color(hex: 0x5AD1FF)
        case .data: return Color(hex: 0x7FC8F8)
        case .pdf: return Color(hex: 0xFF6B6B)
        case .archive: return Color(hex: 0x6FD38A)
        case .app: return Color(hex: 0x8E9BFF)
        case .document: return Color(hex: 0x5B8CFF)
        case .spreadsheet: return Color(hex: 0x34C77B)
        case .presentation: return Color(hex: 0xFF9F43)
        case .ebook: return Color(hex: 0xD9A86C)
        case .font: return Color(hex: 0xE5E5EA)
        case .database: return Color(hex: 0xF2C94C)
        case .disk: return Color(hex: 0xA0A0AA)
        case .binary: return Color(hex: 0x8E8E92)
        }
    }

    /// Types whose natural "open" is the text editor (when the content really is text).
    var editsAsText: Bool {
        switch self {
        case .text, .markdown, .code, .json, .data, .subtitle: return true
        default: return false
        }
    }

    // Extension tables

    private static let table: [String: LibraryFileType] = {
        var t: [String: LibraryFileType] = [:]
        func add(_ type: LibraryFileType, _ exts: String) {
            for e in exts.split(separator: " ") { t[String(e)] = type }
        }
        add(.video, "mp4 m4v mkv avi mov webm wmv flv mpg mpeg 3gp mts m2ts")
        add(.audio, "mp3 m4a flac wav aac ogg oga opus aiff aif alac wma caf")
        add(.image, "jpg jpeg png heic heif gif webp bmp tif tiff svg ico raw dng")
        add(.subtitle, "srt vtt ass ssa lrc sub sbv")
        add(.text, "txt log nfo cue me readme")
        add(.markdown, "md markdown mdown")
        add(.code, "swift js mjs cjs ts jsx tsx css scss sass less html htm py rb go rs java kt kts c h m mm cpp cc cxx hpp cs php sh zsh bash fish sql gpc lua r pl dart vue svelte gradle cmake mk bat ps1 asm s")
        add(.json, "json jsonc json5 geojson")
        add(.data, "xml plist yml yaml toml ini conf cfg env properties m3u m3u8 gitignore editorconfig strings xcconfig entitlements")
        add(.pdf, "pdf")
        add(.archive, "zip rar 7z tar gz tgz bz2 xz cbz cbr")
        add(.app, "ipa apk xapk aab pkg deb jar")
        add(.document, "doc docx pages rtf odt")
        add(.spreadsheet, "xls xlsx numbers ods csv tsv")
        add(.presentation, "ppt pptx key odp")
        add(.ebook, "epub mobi azw azw3 fb2")
        add(.font, "ttf otf woff woff2")
        add(.model, "gguf safetensors mlmodel mlpackage onnx tflite")
        add(.database, "sqlite sqlite3 db realm")
        add(.disk, "dmg iso img")
        return t
    }()

    /// Extensions that are plain text even though their type isn't a "text" type.
    static let textCapable: Set<String> = ["csv", "tsv", "svg", "fb2"]

    /// Zip containers LibraryZip can extract.
    static let zipLike: Set<String> = ["zip", "ipa", "apk", "xapk", "jar", "cbz"]

    /// Extension-only guess. No IO — safe in cell bodies.
    static func quick(_ url: URL) -> LibraryFileType {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty {
            let n = url.lastPathComponent.lowercased()
            if ["makefile", "dockerfile", "podfile", "gemfile", "license", "readme"].contains(n) { return .text }
            return .binary
        }
        return table[ext] ?? .binary
    }

    static func known(_ ext: String) -> Bool { table[ext] != nil }
}

// MARK: - Detector (content sniffing)

nonisolated struct LibraryFileInfo: Sendable {
    let type: LibraryFileType
    let isText: Bool          // decodes as UTF-8 → can open in the editor
    let isZip: Bool           // PK zip container LibraryZip can extract
    let label: String         // "IPA", "PDF", "TEXT"…

    /// Tap goes straight to the editor.
    var prefersEditor: Bool { isText && (type.editsAsText || type == .binary) }
}

nonisolated enum LibraryFileDetector {
    private final class Box { let info: LibraryFileInfo; init(_ i: LibraryFileInfo) { info = i } }
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()

    /// Full detection (reads at most 8 KB once per file version; cached by path + size + mtime).
    static func info(for url: URL) -> LibraryFileInfo {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        let size = v?.fileSize ?? 0
        let key = "\(url.path)|\(size)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit.info }
        let info = detect(url, size: size)
        cache.setObject(Box(info), forKey: key)
        return info
    }

    private static func detect(_ url: URL, size: Int) -> LibraryFileInfo {
        let ext = url.pathExtension.lowercased()
        var type = LibraryFileType.quick(url)
        let head = readHead(url)

        // Known media / binary formats never open as text (no point decoding a 4 GB mkv).
        let textCandidate = type.editsAsText || LibraryFileType.textCapable.contains(ext)
            || type == .binary || ext == "ts"
        var isText = false
        if textCandidate, let head { isText = looksLikeText(head) }

        // ".ts" is TypeScript when it's text, an MPEG transport stream otherwise.
        if ext == "ts" && !isText { type = .video }

        // Unknown / missing extension: identify binaries by their magic number.
        if type == .binary, !isText, let head, let m = magic(head) { type = m }
        if type == .binary && isText { type = .text }

        let pk = head.map { $0.starts(with: [0x50, 0x4B, 0x03, 0x04]) } ?? false
        let isZip = pk && (LibraryFileType.zipLike.contains(ext) || !LibraryFileType.known(ext))

        let label = ext.isEmpty ? (isText ? "TEXT" : type.title.uppercased()) : ext.uppercased()
        return LibraryFileInfo(type: type, isText: isText, isZip: isZip, label: String(label.prefix(6)))
    }

    private static func readHead(_ url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 8192)) ?? Data()
    }

    /// UTF-8 with no NUL bytes. Allows a multi-byte character cut off at the 8 KB boundary.
    static func looksLikeText(_ d: Data) -> Bool {
        if d.isEmpty { return true }
        if d.contains(0) { return false }
        for cut in 0...3 where d.count > cut {
            if String(data: d.dropLast(cut), encoding: .utf8) != nil { return true }
            if d.count < 8192 { break }      // whole file read: no boundary to excuse
        }
        return false
    }

    private static func magic(_ d: Data) -> LibraryFileType? {
        let b = [UInt8](d.prefix(16))
        func has(_ p: [UInt8], at o: Int = 0) -> Bool {
            b.count >= o + p.count && Array(b[o..<(o + p.count)]) == p
        }
        if has([0x50, 0x4B, 0x03, 0x04]) { return .archive }
        if has(Array("%PDF".utf8)) { return .pdf }
        if has([0x89, 0x50, 0x4E, 0x47]) || has([0xFF, 0xD8, 0xFF]) || has(Array("GIF8".utf8)) { return .image }
        if has(Array("ID3".utf8)) || has(Array("fLaC".utf8)) || has(Array("OggS".utf8)) { return .audio }
        if has(Array("ftyp".utf8), at: 4) || has([0x1A, 0x45, 0xDF, 0xA3]) { return .video }
        if has(Array("SQLite format 3".utf8)) { return .database }
        if has(Array("Rar!".utf8)) || has([0x37, 0x7A, 0xBC, 0xAF]) || has([0x1F, 0x8B]) { return .archive }
        return nil
    }
}

// MARK: - Type icon (tabbed, flat colour, darker glyph)

struct OrbitTypeIcon: View {
    let type: LibraryFileType
    var side: CGFloat = 50

    var body: some View {
        let w = side, h = side * 0.8
        ZStack {
            OrbitFolderBack()
                .fill(LinearGradient(colors: [type.color, type.color.opacity(0.86)],
                                     startPoint: .top, endPoint: .bottom))
            OrbitFolderBack()
                .stroke(Color.white.opacity(0.18), lineWidth: max(0.5, side * 0.012))
            Image(systemName: type.symbol)
                .font(.system(size: side * 0.3, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.32))
                .offset(y: h * 0.07)
        }
        .frame(width: w, height: h)
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: - File action sheet

enum LibraryFileAction: Equatable {
    case edit, view, play, extract, extractTo, extractDelete, zip
    case upload, chat, move, copy, duplicate, rename, info, trash
}

struct LibraryFileSheet: View {
    let entry: LibraryEntry
    let info: LibraryFileInfo
    let canPreview: Bool
    let driveSignedIn: Bool
    let onAction: (LibraryFileAction) -> Void

    private var baseName: String { entry.url.deletingPathExtension().lastPathComponent }
    private var sizeText: String { ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                header
                openGroup
                archiveGroup
                group {
                    ShareLink(item: entry.url) {
                        row("square.and.arrow.up", "Share", tint: Color(hex: 0x5AD1FF))
                    }
                    .buttonStyle(.plain)
                    if driveSignedIn {
                        divider
                        action(.upload, "icloud.and.arrow.up", "Upload to Drive", tint: LibraryCloudTheme.tint, chevron: true)
                    }
                    divider
                    action(.chat, "bubble.left.and.bubble.right.fill", "Send via RS Chat", tint: Color(hex: 0x3DDBB5))
                }
                group {
                    action(.move, "folder.fill", "Move", tint: Color(hex: 0xFFD27A), chevron: true)
                    divider
                    action(.copy, "doc.on.doc.fill", "Copy to", tint: Color(hex: 0xFFD27A), chevron: true)
                    divider
                    action(.duplicate, "plus.square.on.square", "Duplicate", tint: Color(hex: 0xA78BFA))
                    divider
                    action(.rename, "pencil", "Rename", tint: Color(hex: 0xA78BFA))
                    divider
                    action(.info, "info.circle.fill", "Info", tint: LibraryTheme.secondary, chevron: true)
                }
                group {
                    action(.trash, "trash.fill", "Move to Trash", tint: LibraryTheme.danger, destructive: true)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(36)
        .presentationBackground(Color(hex: 0x1C1C1E))
        .preferredColorScheme(.dark)
    }

    // Header: icon, name, "15.1 MB · IPA", close

    private var header: some View {
        HStack(spacing: 14) {
            if entry.kind == .image || entry.kind == .video {
                LibraryTile(entry: entry, side: 58, corner: 14)
            } else {
                OrbitTypeIcon(type: info.type, side: 64)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(2).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(sizeText)
                    Text("·")
                    Text(info.label)
                    if info.isText && !info.type.editsAsText {
                        Text("· Text").foregroundColor(info.type.color)
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 8)
            CloseButton()
        }
        .padding(.horizontal, 4)
    }

    // Open: Edit / Play / View

    @ViewBuilder
    private var openGroup: some View {
        let showEdit = info.isText
        let showPlay = info.type == .audio
        let showView = canPreview && !showPlay
        if showEdit || showPlay || showView {
            group {
                if showPlay {
                    action(.play, "play.fill", "Play", tint: LibraryFileType.audio.color, chevron: true)
                }
                if info.prefersEditor {
                    action(.edit, "pencil.and.scribble", "Edit", tint: LibraryFileType.text.color,
                           detail: "Text editor", chevron: true)
                    if showView { divider; action(.view, "eye.fill", "Quick Look", tint: Color(hex: 0x7FD3FF), chevron: true) }
                } else {
                    if showView {
                        if showPlay { divider }
                        action(.view, "eye.fill", "View", tint: Color(hex: 0x7FD3FF), chevron: true)
                    }
                    if showEdit {
                        divider
                        action(.edit, "pencil.and.scribble", "Open in Editor", tint: LibraryFileType.text.color, chevron: true)
                    }
                }
            }
        }
    }

    // Archive: Extract / Extract to Folder / Extract and Delete — or Compress

    @ViewBuilder
    private var archiveGroup: some View {
        if info.isZip {
            group {
                action(.extract, "archivebox.fill", "Extract", tint: Color(hex: 0x6FD38A), detail: baseName, detailArrow: true)
                divider
                action(.extractTo, "folder.fill.badge.plus", "Extract to Folder", tint: Color(hex: 0xFFD27A), chevron: true)
                divider
                action(.extractDelete, "trash.fill", "Extract and Delete", tint: LibraryTheme.danger, destructive: true)
            }
        } else {
            group {
                action(.zip, "doc.zipper", "Compress", tint: Color(hex: 0x6FD38A), detail: baseName + ".zip", detailArrow: true)
            }
        }
    }

    // Building blocks

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.07)))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.leading, 76)
    }

    private func action(_ a: LibraryFileAction, _ symbol: String, _ title: String, tint: Color,
                        detail: String? = nil, detailArrow: Bool = false,
                        chevron: Bool = false, destructive: Bool = false) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onAction(a)
        } label: {
            row(symbol, title, tint: tint, detail: detail, detailArrow: detailArrow,
                chevron: chevron, destructive: destructive)
        }
        .buttonStyle(SheetRowStyle())
    }

    private func row(_ symbol: String, _ title: String, tint: Color, detail: String? = nil,
                     detailArrow: Bool = false, chevron: Bool = false, destructive: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(tint.opacity(0.2)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(destructive ? Color(hex: 0xFF8A85) : .white)
                if let detail {
                    HStack(spacing: 5) {
                        if detailArrow { Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .semibold)) }
                        Text(detail).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 14))
                    .foregroundColor(LibraryTheme.secondary)
                }
            }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(LibraryTheme.secondary)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// Close button that dismisses the presenting sheet.
private struct CloseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color.white.opacity(0.75))
                .frame(width: 42, height: 42)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(OrbitPressStyle(scale: 0.9))
        .accessibilityLabel("Close")
    }
}

private struct SheetRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.08 : 0))
    }
}