//
//  ThunderNaming.swift
//  Name sanitization (NFC, illegal characters, trailing dots/spaces, 255-byte limit, extension
//  policy) and token templates: {name} {ext} {date:yyyy-MM} {created:…} {modified:…} {added:…}
//  {kind} {counter:3} {parent} {artist} {album} {year} {camera}.
//

import Foundation

// MARK: - Sanitizing

nonisolated enum ThunderNaming {
    /// APFS / HFS+ limit for one path component, in UTF-8 bytes.
    static let maxBytes = 255
    static let fallback = "Untitled"

    /// Cleans one path component: NFC, no "/" ":" "\\" (replaced by "-"), no control characters,
    /// no leading dots (would hide the item), no leading spaces, no trailing dots or spaces.
    static func clean(_ raw: String) -> String {
        let nfc = raw.precomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for u in nfc.unicodeScalars {
            switch u.value {
            case 0x2F, 0x3A, 0x5C:             scalars.append("-")       // / : \
            case 0x00...0x1F, 0x7F, 0x80...0x9F: continue                // C0 / C1 controls
            default:                           scalars.append(u)
            }
        }
        var s = String(scalars)
        while let f = s.first, f == "." || f.isWhitespace { s.removeFirst() }
        s = trimTrailing(s)
        if s.isEmpty || s == "." || s == ".." { return fallback }
        return s
    }

    static func trimTrailing(_ raw: String) -> String {
        var s = raw
        while let l = s.last, l == "." || l == " " || l.isWhitespace { s.removeLast() }
        return s
    }

    /// Splits "name.ext" (packages and dot-files handled: ".env" has no extension).
    static func split(_ name: String) -> (base: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        guard !ext.isEmpty else { return (name, "") }
        let base = ns.deletingPathExtension
        return base.isEmpty ? (name, "") : (base, ext)
    }

    /// Cuts the base (whole characters, so emoji and Arabic survive) until base + "." + ext fits.
    static func fit(base rawBase: String, ext: String) -> String {
        let suffix = ext.isEmpty ? "" : "." + ext
        var base = rawBase
        while (base + suffix).utf8.count > maxBytes, !base.isEmpty { base.removeLast() }
        base = trimTrailing(base)
        if base.isEmpty { base = fallback }
        return base + suffix
    }

    /// A sanitized full name for a file. The original extension is never removed or changed
    /// (only its case, when `lowercaseExtension`); if the rendered name already ends with it,
    /// it isn't doubled.
    static func fileName(rendered: String, originalExt: String, lowercaseExtension: Bool) -> String {
        var base = clean(rendered)
        guard !originalExt.isEmpty else { return fit(base: base, ext: "") }
        let dotted = "." + originalExt.lowercased()
        if base.lowercased().hasSuffix(dotted), base.count > dotted.count {
            base = String(base.dropLast(dotted.count))
            base = trimTrailing(base)
            if base.isEmpty { base = fallback }
        }
        let ext = lowercaseExtension ? originalExt.lowercased() : originalExt
        return fit(base: base, ext: ext)
    }

    /// Sanitized folder name (no extension handling).
    static func folderName(_ raw: String) -> String { fit(base: clean(raw), ext: "") }

    /// "name.ext" → "name (2).ext" → "name (3).ext" until `isFree` says yes.
    static func keepBoth(_ url: URL, isFree: (URL) -> Bool) -> URL {
        let dir = url.deletingLastPathComponent()
        let (base, ext) = split(url.lastPathComponent)
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent(fit(base: "\(base) (\(n))", ext: ext))
            if isFree(candidate) { return candidate }
            n += 1
        }
    }

    /// Case- and normalization-insensitive key for comparing paths on APFS (case-insensitive).
    static func key(_ url: URL) -> String {
        var p = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        if p.hasPrefix("/private/") { p = String(p.dropFirst(8)) }
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p.lowercased()
    }
}

// MARK: - Date formatting (not Sendable: one cache per planning task)

nonisolated final class ThunderFormatterCache {
    private var formatters: [String: DateFormatter] = [:]

    func string(_ date: Date, format: String) -> String {
        if let f = formatters[format] { return f.string(from: date) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = format
        formatters[format] = f
        return f.string(from: date)
    }
}

// MARK: - Templates

nonisolated struct ThunderTemplate: Hashable, Sendable {
    nonisolated enum Piece: Hashable, Sendable {
        case literal(String)
        case token(String, String?)
    }

    static let tokens: [(name: String, help: String)] = [
        ("name", "File name without extension"),
        ("ext", "Extension"),
        ("date", "Photo date, else created (format: {date:yyyy-MM})"),
        ("created", "Created date ({created:yyyy-MM-dd})"),
        ("modified", "Modified date"),
        ("added", "Date added to the folder"),
        ("kind", "Images, Videos, Audio, Documents…"),
        ("counter", "Number, zero-padded ({counter:3} → 001)"),
        ("parent", "Parent folder name"),
        ("artist", "Audio artist"),
        ("album", "Audio album"),
        ("year", "Audio year"),
        ("camera", "Camera model (photos)")
    ]

    static let tokenNames: Set<String> = Set(tokens.map(\.name))

    let raw: String
    let pieces: [Piece]
    let error: ThunderError?

    init(_ raw: String) {
        self.raw = raw
        var out: [Piece] = []
        var literal = ""
        var err: ThunderError?
        var i = raw.startIndex
        while i < raw.endIndex {
            let c = raw[i]
            if c == "{" {
                guard let close = raw[i...].firstIndex(of: "}") else { err = .invalidTemplate(raw); break }
                let body = String(raw[raw.index(after: i)..<close])
                if body.contains("{") { err = .invalidTemplate(raw); break }
                if !literal.isEmpty { out.append(.literal(literal)); literal = "" }
                let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let name = parts.first.map { String($0).trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
                let arg = parts.count > 1 ? String(parts[1]) : nil
                if !Self.tokenNames.contains(name) { err = .invalidTemplate(raw); break }
                out.append(.token(name, arg))
                i = raw.index(after: close)
            } else if c == "}" {
                err = .invalidTemplate(raw)
                break
            } else {
                literal.append(c)
                i = raw.index(after: i)
            }
        }
        if !literal.isEmpty && err == nil { out.append(.literal(literal)) }
        pieces = out
        error = err
    }

    var isValid: Bool { error == nil }

    var usesCounter: Bool {
        pieces.contains { if case .token("counter", _) = $0 { return true }; return false }
    }

    var needs: ThunderMetadataNeeds {
        var n: ThunderMetadataNeeds = []
        for p in pieces {
            guard case .token(let name, _) = p else { continue }
            switch name {
            case "date", "camera":          n.insert(.exif)
            case "artist", "album", "year": n.insert(.audio)
            default: break
            }
        }
        return n
    }

    /// Renders the template. Token values never contain "/" (so "AC/DC" can't create folders).
    func render(_ f: ThunderFileFacts, counter: Int = 1, formatters: ThunderFormatterCache) throws -> String {
        if let error { throw error }
        var s = ""
        for p in pieces {
            switch p {
            case .literal(let l): s += l
            case .token(let name, let arg):
                s += Self.safe(value(name, arg, f, counter: counter, formatters: formatters))
            }
        }
        return s
    }

    private func value(_ name: String, _ arg: String?, _ f: ThunderFileFacts, counter: Int,
                       formatters: ThunderFormatterCache) -> String {
        func fmt(_ d: Date?, _ def: String) -> String {
            guard let d else { return "Unknown Date" }
            return formatters.string(d, format: (arg?.isEmpty == false ? arg! : def))
        }
        switch name {
        case "name":     return f.baseName
        case "ext":      return f.ext
        case "date":     return fmt(f.bestDate, "yyyy-MM-dd")
        case "created":  return fmt(f.created, "yyyy-MM-dd")
        case "modified": return fmt(f.modified, "yyyy-MM-dd")
        case "added":    return fmt(f.added ?? f.created, "yyyy-MM-dd")
        case "kind":     return f.kind.folderName
        case "counter":
            let width = max(1, min(Int(arg ?? "") ?? 1, 9))
            let digits = String(counter)
            return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
        case "parent":   return f.parentName
        case "artist":   return Self.nonEmpty(f.meta.artist) ?? "Unknown Artist"
        case "album":    return Self.nonEmpty(f.meta.album) ?? "Unknown Album"
        case "year":     return f.meta.year.map(String.init) ?? "Unknown Year"
        case "camera":   return Self.nonEmpty(f.meta.camera) ?? "Unknown Camera"
        default:         return ""
        }
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func safe(_ v: String) -> String {
        v.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    /// Example output for the editor, with fixed sample facts.
    func preview(formatters: ThunderFormatterCache) -> String {
        let sample = ThunderFileFacts(url: URL(fileURLWithPath: "/Library/Holiday/IMG_2041.HEIC"),
                                      scopeRoot: URL(fileURLWithPath: "/Library"), isPackage: false,
                                      size: 2_400_000, created: Date(timeIntervalSince1970: 1_717_200_000),
                                      modified: Date(timeIntervalSince1970: 1_717_300_000),
                                      added: Date(timeIntervalSince1970: 1_717_300_000),
                                      typeIdentifier: "public.heic", tags: [], stamps: [],
                                      meta: ThunderMetadata(loaded: [.exif, .audio],
                                                            exifDate: Date(timeIntervalSince1970: 1_717_100_000),
                                                            camera: "iPhone 16 Pro", hasGPS: true,
                                                            artist: "Artist", album: "Album", year: 2024))
        return (try? render(sample, counter: 1, formatters: formatters)) ?? "—"
    }
}

// MARK: - Folder templates

nonisolated enum ThunderFolderTemplate {
    /// Resolves a folder template. "~/A/B" → Library root/A/B; "A/B" or "/A/B" → scope root/A/B.
    /// Each component is rendered, then sanitized. ".." is rejected.
    static func resolve(_ raw: String, facts: ThunderFileFacts, scopeRoot: URL, libraryRoot: URL,
                        formatters: ThunderFormatterCache) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespaces)
        var base = scopeRoot
        if text.hasPrefix("~/") || text == "~" {
            base = libraryRoot
            text = String(text.dropFirst(min(2, text.count)))
        }
        let rawComponents = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var url = base
        for comp in rawComponents {
            let trimmed = comp.trimmingCharacters(in: .whitespaces)
            if trimmed == ".." { throw ThunderError.outsideScope(raw) }
            if trimmed == "." || trimmed.isEmpty { continue }
            let rendered = try ThunderTemplate(trimmed).render(facts, formatters: formatters)
            url.appendPathComponent(ThunderNaming.folderName(rendered), isDirectory: true)
        }
        return url
    }
}
