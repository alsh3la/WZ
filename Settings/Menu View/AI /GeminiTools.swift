//
//  GeminiTools.swift
//  Gemini engine — the functions the model may call, and the text extraction shared with attachments.
//
//  Everything is confined to the app's Documents folder. Reading is free; writing is only
//  ever PLANNED here and lands on disk after the user taps Save.
//

import Foundation
import PDFKit

/// A file Gemini wants to save. Nothing touches disk until the user taps Save.
struct GeminiPendingWrite: Identifiable {
    let id = UUID()
    let url: URL
    let displayPath: String      // relative to Documents
    let data: Data
    let replaces: Bool           // true when it will overwrite an existing file
    let summary: String
    let preview: String

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }
}

enum GeminiAppTools {

    // MARK: Declarations (sent with every request when tools are on)

    static let declarations: [GeminiFunctionDeclaration] = [
        GeminiFunctionDeclaration(
            name: "get_current_datetime",
            description: "Current local date, time and time zone on the user's device.",
            parameters: nil),
        GeminiFunctionDeclaration(
            name: "list_documents",
            description: "List files and folders in the user's Documents folder (the app's Library). Folders end with a slash.",
            parameters: .object(nil, ["path": .string("Folder relative to Documents. Leave empty for the top level.")])),
        GeminiFunctionDeclaration(
            name: "read_document",
            description: "Read a text, source, subtitle, lyrics or PDF file from Documents. Returns the beginning of the file.",
            parameters: .object(nil, [
                "path": .string("File path relative to Documents, e.g. Lyrics/song.lrc"),
                "max_chars": .integer("Maximum characters to return (default 12000, max 40000).")
            ], required: ["path"])),
        GeminiFunctionDeclaration(
            name: "write_document",
            description: "Save a text file into Documents. The user is shown the file and must tap Save, so call it once with the FINAL content. By default an existing name is never replaced (a numbered copy is saved instead). Never use it to rewrite a file whose read_document result was truncated.",
            parameters: .object(nil, [
                "path": .string("Destination relative to Documents, e.g. Lyrics/song fixed.lrc. Folders are created."),
                "content": .string("The complete file text."),
                "overwrite": .boolean("Only true when the user explicitly asked to replace the existing file.")
            ], required: ["path", "content"])),
        GeminiFunctionDeclaration(
            name: "shift_timestamps",
            description: "Fix subtitle or lyrics timing by moving EVERY timestamp of a .srt, .vtt or .lrc file by a fixed offset, done locally (no need to read or rewrite the file). Positive = later, negative = earlier. The user must tap Save. The original is kept unless overwrite is true.",
            parameters: .object(nil, [
                "path": .string("File relative to Documents."),
                "offset_seconds": GeminiSchema(type: "NUMBER", description: "Seconds to add to every timestamp, e.g. 2.5 or -1.2."),
                "save_as": .string("Optional new path relative to Documents. Default: next to the original with “ (synced)” added."),
                "overwrite": .boolean("Only true when the user explicitly asked to replace the original.")
            ], required: ["path", "offset_seconds"])),
        GeminiFunctionDeclaration(
            name: "convert_currency",
            description: "Convert an amount between two currencies using live exchange rates.",
            parameters: .object(nil, [
                "amount": GeminiSchema(type: "NUMBER", description: "Amount to convert."),
                "from": .string("ISO currency code, e.g. USD."),
                "to": .string("ISO currency code, e.g. BHD.")
            ], required: ["amount", "from", "to"]))
    ]

    /// Tools that need `await` or a user tap, so the chat model runs them itself.
    static func isWriteTool(_ name: String) -> Bool { name == "write_document" || name == "shift_timestamps" }
    static let currencyToolName = "convert_currency"

    // MARK: UI label for a call ("Read song.lrc")

    static func label(for call: GeminiFunctionCall) -> String {
        let path = call.args?["path"]?.string ?? ""
        switch call.name {
        case "get_current_datetime": return "Checked the date and time"
        case "list_documents":       return path.isEmpty ? "Listed Documents" : "Listed Documents/\(path)"
        case "read_document":        return "Read \((path as NSString).lastPathComponent)"
        case "write_document":       return "Prepared \((path as NSString).lastPathComponent)"
        case "shift_timestamps":     return "Prepared synced \((path as NSString).lastPathComponent)"
        case "convert_currency":
            let from = call.args?["from"]?.string?.uppercased() ?? "?"
            let to = call.args?["to"]?.string?.uppercased() ?? "?"
            return "Converted \(from) to \(to)"
        default:                     return "Used \(call.name)"
        }
    }

    // MARK: Execution

    static func run(_ call: GeminiFunctionCall) -> [String: GeminiJSON] {
        let args = call.args ?? [:]
        switch call.name {
        case "get_current_datetime":
            let now = Date()
            let iso = ISO8601DateFormatter()
            iso.timeZone = .current
            let weekday = DateFormatter()
            weekday.dateFormat = "EEEE"
            return ["iso": .string(iso.string(from: now)),
                    "weekday": .string(weekday.string(from: now)),
                    "timezone": .string(TimeZone.current.identifier)]
        case "list_documents":
            return list(args["path"]?.string ?? "")
        case "read_document":
            return read(args["path"]?.string ?? "", maxChars: args["max_chars"]?.int ?? 12_000)
        default:
            return fail("Unknown tool “\(call.name)”.")
        }
    }

    private static func fail(_ message: String) -> [String: GeminiJSON] { ["error": .string(message)] }

    // MARK: Documents

    private static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL
    }

    /// Resolves a relative path and refuses anything that escapes Documents ("../").
    private static func resolve(_ relative: String) -> URL? {
        let rel = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
        let base = root
        let url = rel.isEmpty ? base : base.appendingPathComponent(rel).standardizedFileURL
        return url.path == base.path || url.path.hasPrefix(base.path + "/") ? url : nil
    }

    private static func list(_ relative: String) -> [String: GeminiJSON] {
        guard let dir = resolve(relative) else { return fail("That path is outside Documents.") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else {
            return fail("Folder not found.")
        }
        let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var lines: [String] = []
        for url in sorted.prefix(200) {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                lines.append(url.lastPathComponent + "/")
            } else {
                let size = ByteCountFormatter.string(fromByteCount: Int64(values?.fileSize ?? 0), countStyle: .file)
                lines.append("\(url.lastPathComponent) (\(size))")
            }
        }
        return ["items": .array(lines.map { .string($0) }),
                "count": .number(Double(items.count)),
                "truncated": .bool(items.count > 200)]
    }

    private static func read(_ relative: String, maxChars: Int) -> [String: GeminiJSON] {
        guard !relative.isEmpty, let url = resolve(relative) else { return fail("That path is outside Documents.") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return fail("File not found.")
        }
        let limit = min(max(maxChars, 500), 40_000)
        guard let result = extractText(from: url, limit: limit) else {
            return fail("This file has no readable text (binary, image or scanned PDF).")
        }
        return ["content": .string(result.text), "truncated": .bool(result.truncated)]
    }

    // MARK: Writing (always planned first, saved only after the user taps Save)

    struct ToolFailure: Error { let message: String }

    private static let maxWriteBytes = 1_000_000

    static func planWrite(_ call: GeminiFunctionCall) -> Result<GeminiPendingWrite, ToolFailure> {
        let args = call.args ?? [:]
        let overwrite = args["overwrite"]?.bool ?? false
        guard let rel = args["path"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !rel.isEmpty else {
            return .failure(ToolFailure(message: "Missing path."))
        }

        switch call.name {
        case "write_document":
            guard let content = args["content"]?.string else { return .failure(ToolFailure(message: "Missing content.")) }
            return makePlan(relative: rel, text: content, overwrite: overwrite, summary: "New text file")

        case "shift_timestamps":
            guard let raw = args["offset_seconds"]?.string, let offset = Double(raw), offset.isFinite, abs(offset) <= 36_000 else {
                return .failure(ToolFailure(message: "offset_seconds must be a number of seconds."))
            }
            guard let src = resolve(rel) else { return .failure(ToolFailure(message: "That path is outside Documents.")) }
            let ext = src.pathExtension.lowercased()
            guard ["srt", "vtt", "lrc"].contains(ext) else {
                return .failure(ToolFailure(message: "Only .srt, .vtt and .lrc files can be shifted."))
            }
            guard let handle = try? FileHandle(forReadingFrom: src),
                  let data = try? handle.read(upToCount: Int(LibraryEntry.maxEditableSize) + 1) else {
                return .failure(ToolFailure(message: "File not found."))
            }
            try? handle.close()
            guard data.count <= Int(LibraryEntry.maxEditableSize) else { return .failure(ToolFailure(message: "File is too large.")) }
            guard let text = String(data: data, encoding: .utf8) else {
                return .failure(ToolFailure(message: "The file isn’t UTF-8 text."))
            }
            guard let shifted = shiftTimestamps(text, ext: ext, deltaMS: Int((offset * 1000).rounded())) else {
                return .failure(ToolFailure(message: "No timestamps found in that file."))
            }

            let originalRel = relativePath(of: src)
            let destination: String
            let replace: Bool
            if let custom = args["save_as"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                destination = custom; replace = overwrite
            } else if overwrite {
                destination = originalRel; replace = true
            } else {
                destination = (originalRel as NSString).deletingPathExtension + " (synced)." + ext; replace = false
            }
            let sign = offset >= 0 ? "+" : "−"
            let summary = "Shifts \(shifted.count) timestamps by \(sign)\(GeminiCurrency.number(abs(offset), fixed: false)) s"
            return makePlan(relative: destination, text: shifted.text, overwrite: replace, summary: summary)

        default:
            return .failure(ToolFailure(message: "Unknown tool."))
        }
    }

    private static func relativePath(of url: URL) -> String {
        let base = root.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : url.lastPathComponent
    }

    private static func makePlan(relative: String, text: String, overwrite: Bool, summary: String) -> Result<GeminiPendingWrite, ToolFailure> {
        guard var url = resolve(relative), url.path != root.path else {
            return .failure(ToolFailure(message: "That path is outside Documents."))
        }
        if url.lastPathComponent.hasPrefix(".") { return .failure(ToolFailure(message: "Hidden file names aren’t allowed.")) }
        if url.pathExtension.isEmpty { url.appendPathExtension("txt") }
        guard LibraryEntry.editableExtensions.contains(url.pathExtension.lowercased()) else {
            return .failure(ToolFailure(message: "Only text file types can be saved (txt, md, json, csv, srt, vtt, lrc, …)."))
        }
        guard let data = text.data(using: .utf8), data.count <= maxWriteBytes else {
            return .failure(ToolFailure(message: "Content is too large to save (limit 1 MB)."))
        }

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if exists && isDir.boolValue { return .failure(ToolFailure(message: "A folder with that name already exists.")) }

        let replaces = exists && overwrite
        let final = (exists && !overwrite) ? LibraryStore.uniqueURL(url) : url
        return .success(GeminiPendingWrite(url: final, displayPath: relativePath(of: final), data: data,
                                           replaces: replaces, summary: summary,
                                           preview: String(text.prefix(700))))
    }

    /// Writes an approved plan. Re-checks the destination is still inside Documents.
    static func commit(_ plan: GeminiPendingWrite) throws {
        let base = root.path
        let path = plan.url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: plan.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plan.data.write(to: plan.url, options: .atomic)
    }

    // MARK: Timestamp shifting (.srt / .vtt / .lrc)

    static func shiftTimestamps(_ text: String, ext: String, deltaMS: Int) -> (text: String, count: Int)? {
        let result: (String, Int)
        switch ext {
        case "srt", "vtt": result = shiftCues(text, deltaMS)
        case "lrc":        result = shiftLRC(text, deltaMS)
        default:           return nil
        }
        return result.1 > 0 ? (result.0, result.1) : nil
    }

    private static func replacing(_ s: String, regex: NSRegularExpression,
                                  _ transform: (NSTextCheckingResult, NSString) -> String) -> (String, Int) {
        let ns = s as NSString
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (s, 0) }
        let out = NSMutableString(string: s)
        for m in matches.reversed() { out.replaceCharacters(in: m.range, with: transform(m, ns)) }
        return (out as String, matches.count)
    }

    private static let cueTime = try! NSRegularExpression(pattern: #"(?:(\d{1,2}):)?(\d{2}):(\d{2})([.,])(\d{3})"#)
    private static let lrcTime = try! NSRegularExpression(pattern: #"([\[<])(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?([\]>])"#)

    /// Only lines containing "-->" are touched, so cue text can't be damaged.
    private static func shiftCues(_ text: String, _ delta: Int) -> (String, Int) {
        var count = 0
        let lines = text.components(separatedBy: "\n").map { line -> String in
            guard line.contains("-->") else { return line }
            let (new, n) = replacing(line, regex: cueTime) { m, ns in
                func group(_ i: Int) -> String? {
                    m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
                }
                let hours = group(1).flatMap { Int($0) }
                let minutes = Int(group(2) ?? "0") ?? 0
                let seconds = Int(group(3) ?? "0") ?? 0
                let millis = Int(group(5) ?? "0") ?? 0
                let separator = group(4) ?? ","
                let total = max(0, (((hours ?? 0) * 60 + minutes) * 60 + seconds) * 1000 + millis + delta)
                let hh = total / 3_600_000, mm = total / 60_000 % 60, ss = total / 1000 % 60, ms = total % 1000
                let head = (hours != nil || hh > 0) ? String(format: "%02d:%02d:%02d", hh, mm, ss)
                                                    : String(format: "%02d:%02d", mm, ss)
                return head + separator + String(format: "%03d", ms)
            }
            count += n
            return new
        }
        return (lines.joined(separator: "\n"), count)
    }

    /// `[mm:ss.xx]` line tags and `<mm:ss.xx>` word tags. Metadata like `[ar:Artist]` never matches.
    private static func shiftLRC(_ text: String, _ delta: Int) -> (String, Int) {
        replacing(text, regex: lrcTime) { m, ns in
            func group(_ i: Int) -> String? {
                m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
            }
            let open = group(1) ?? "["
            let close = group(5) ?? "]"
            let minutes = Int(group(2) ?? "0") ?? 0
            let seconds = Int(group(3) ?? "0") ?? 0
            let fraction = group(4)
            let digits = fraction?.count ?? 0
            let unit = [1000, 100, 10, 1][digits]            // ms per fraction unit
            let fractionMS = (Int(fraction ?? "0") ?? 0) * (digits == 0 ? 0 : unit)
            let total = max(0, (minutes * 60 + seconds) * 1000 + fractionMS + delta)
            var out = open + String(format: "%02d:%02d", total / 60_000, total / 1000 % 60)
            if digits > 0 { out += "." + String(format: "%0\(digits)d", (total % 1000) / unit) }
            return out + close
        }
    }

    // MARK: Text extraction (tools + attachments)

    /// UTF-8 text or a PDF's selectable text, cut to `limit` characters. nil for binary / empty files.
    static func extractText(from url: URL, limit: Int) -> (text: String, truncated: Bool)? {
        var text: String
        var cutByBytes = false

        if url.pathExtension.lowercased() == "pdf" {
            guard let s = PDFDocument(url: url)?.string, !s.isEmpty else { return nil }
            text = s
        } else {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let cap = limit * 4                      // a character is at most 4 UTF-8 bytes
            guard let data = try? handle.read(upToCount: cap), !data.isEmpty else { return nil }
            if data.prefix(1024).contains(0) { return nil }   // binary
            cutByBytes = data.count == cap
            text = String(decoding: data, as: UTF8.self)
        }

        let truncated = cutByBytes || text.count > limit
        if text.count > limit { text = String(text.prefix(limit)) }
        return (text, truncated)
    }
}
