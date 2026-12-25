//
//  MusicTags.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  MusicTagCodec.swift
//  Reads and writes song tags (title, artist, album, genre, year, track, disc,
//  cover art, lyrics) directly in the audio file.
//
//   • MP3 / AAC (ADTS)  → ID3v2.4 tag at the start of the file (own reader/writer)
//   • FLAC              → Vorbis comment + PICTURE blocks (own reader/writer)
//   • M4A / MP4         → iTunes atoms via AVAssetExportSession passthrough (audio is not re-encoded)
//   • WAV / AIFF / CAF  → can't hold tags; lyrics can be saved as a sidecar .lrc instead
//
//  Every write goes to a temp file first and then atomically replaces the original.
//

import Foundation
import AVFoundation
import CoreMedia
import ImageIO

// MARK: - Model

nonisolated struct MusicTags: Equatable, Sendable {
    var title = ""
    var artist = ""
    var album = ""
    var albumArtist = ""
    var genre = ""
    var year = ""          // "2019" or a full date such as "2019-05-04"
    var track = ""
    var trackTotal = ""
    var disc = ""          // "1" or "1/2"
    var lyrics = ""        // plain text or LRC (with [mm:ss.xx] stamps)
}

nonisolated enum MusicArtworkEdit: Sendable {
    case keep
    case remove
    case replace(Data)     // JPEG or PNG bytes
}

nonisolated enum MusicTagFormat: Sendable {
    case id3, mp4, flac

    static func of(_ url: URL) -> MusicTagFormat? {
        switch url.pathExtension.lowercased() {
        case "mp3", "aac":        return .id3
        case "m4a", "mp4", "m4b": return .mp4
        case "flac":              return .flac
        default:                  return nil
        }
    }

    var label: String {
        switch self {
        case .id3:  return "ID3v2.4 tag"
        case .mp4:  return "MP4 / iTunes tags"
        case .flac: return "Vorbis comments"
        }
    }
}

nonisolated enum MusicTagError: LocalizedError {
    case unsupported
    case invalid(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "This file type can't store tags (supported: MP3, AAC, M4A, FLAC)."
        case .invalid(let s), .failed(let s):
            return s
        }
    }
}

// MARK: - Public API

nonisolated enum MusicTagCodec {
    static func canEdit(_ url: URL) -> Bool { MusicTagFormat.of(url) != nil }

    static func read(_ url: URL) async -> MusicTags {
        switch MusicTagFormat.of(url) {
        case .id3:  return MusicID3.readTags(url)
        case .flac: return MusicFLAC.readTags(url)
        case .mp4:  return await MusicMP4Tags.read(url)
        case nil:
            let t = await MusicScanner.loadMetadata(url)
            var tags = MusicTags()
            tags.title = t.title
            tags.artist = t.artist
            tags.album = t.album
            return tags
        }
    }

    static func write(_ tags: MusicTags, artwork: MusicArtworkEdit, to url: URL) async throws {
        switch MusicTagFormat.of(url) {
        case .id3:  try MusicID3.write(tags, artwork: artwork, to: url)
        case .flac: try MusicFLAC.write(tags, artwork: artwork, to: url)
        case .mp4:  try await MusicMP4Tags.write(tags, artwork: artwork, to: url)
        case nil:   throw MusicTagError.unsupported
        }
    }

    /// Lyrics stored inside the file (ID3 USLT / FLAC LYRICS). Synchronous; M4A lyrics are read through AVFoundation elsewhere.
    static func embeddedLyrics(_ url: URL) -> String? {
        let s: String
        switch MusicTagFormat.of(url) {
        case .id3:  s = MusicID3.readTags(url).lyrics
        case .flac: s = MusicFLAC.readTags(url).lyrics
        default:    return nil
        }
        return MusicTagUtil.trim(s).isEmpty ? nil : s
    }

    /// Cover stored inside the file (ID3 APIC / FLAC PICTURE), front cover preferred.
    /// AVFoundation doesn't expose FLAC pictures, so this reads them directly. M4A returns nil (AVFoundation handles it).
    static func embeddedArtwork(_ url: URL) -> Data? {
        var pics: [(type: Int, data: Data)] = []
        switch MusicTagFormat.of(url) {
        case .id3:
            guard let tag = MusicID3.parse(url) else { return nil }
            for f in tag.frames where f.id == "APIC" {
                if let p = apic(f.body) { pics.append(p) }
            }
        case .flac:
            guard let file = MusicFLAC.parse(url) else { return nil }
            for b in file.blocks where b.type == 6 {
                if let p = flacPicture(b.data) { pics.append(p) }
            }
            // Some editors keep the picture among the comments instead.
            if pics.isEmpty, let c = file.blocks.first(where: { $0.type == 4 }) {
                for (key, value) in MusicFLAC.parseComment(c.data).1 where MusicFLAC.pictureKeys.contains(key.uppercased()) {
                    guard let d = Data(base64Encoded: value, options: .ignoreUnknownCharacters) else { continue }
                    if key.uppercased() == "COVERART" { pics.append((0, d)) } else if let p = flacPicture(d) { pics.append(p) }
                }
            }
        default:
            return nil
        }
        return (pics.first { $0.type == 3 } ?? pics.first)?.data
    }

    /// APIC: encoding(1) mime\0 type(1) description(terminated) data
    private static func apic(_ body: Data) -> (type: Int, data: Data)? {
        let b = [UInt8](body)
        guard b.count > 4 else { return nil }
        let enc = b[0]
        var i = 1
        while i < b.count, b[i] != 0 { i += 1 }
        i += 1
        guard i < b.count else { return nil }
        let type = Int(b[i]); i += 1
        if enc == 1 || enc == 2 {
            while i + 1 < b.count, !(b[i] == 0 && b[i + 1] == 0) { i += 2 }
            i += 2
        } else {
            while i < b.count, b[i] != 0 { i += 1 }
            i += 1
        }
        guard i < b.count else { return nil }
        return (type, Data(b[i...]))
    }

    /// FLAC PICTURE: type, mime, description, w, h, depth, colours, length, data (all big-endian u32 lengths)
    private static func flacPicture(_ d: Data) -> (type: Int, data: Data)? {
        let b = [UInt8](d)
        func be(_ p: Int) -> Int? {
            guard p >= 0, p + 4 <= b.count else { return nil }
            return Int(b[p]) << 24 | Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
        }
        guard let type = be(0), let mimeLen = be(4) else { return nil }
        var p = 8 + mimeLen
        guard let descLen = be(p) else { return nil }
        p += 4 + descLen + 16
        guard let len = be(p), len > 0, p + 4 + len <= b.count else { return nil }
        return (type, Data(b[(p + 4)..<(p + 4 + len)]))
    }

    /// `Song.lrc` next to the audio file. Empty text removes the sidecar.
    static func writeSidecar(_ lyrics: String, for url: URL) throws {
        let side = url.deletingPathExtension().appendingPathExtension("lrc")
        let text = MusicTagUtil.trim(lyrics)
        if text.isEmpty {
            try? FileManager.default.removeItem(at: side)
        } else {
            try text.write(to: side, atomically: true, encoding: .utf8)
        }
    }

    static func hasSidecar(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("lrc").path)
    }

    static func readSidecar(_ url: URL) -> String? {
        try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("lrc"), encoding: .utf8)
    }
}

// MARK: - Small helpers

nonisolated enum MusicTagUtil {
    static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func isPNG(_ d: Data) -> Bool {
        d.count > 8 && [UInt8](d.prefix(4)) == [0x89, 0x50, 0x4E, 0x47]
    }

    static func mime(_ d: Data) -> String { isPNG(d) ? "image/png" : "image/jpeg" }

    static func splitPair(_ s: String) -> (String, String) {
        let parts = s.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let a = parts.first.map { trim(String($0)) } ?? ""
        let b = parts.count > 1 ? trim(String(parts[1])) : ""
        return (a, b)
    }

    static func be32(_ n: Int) -> [UInt8] {
        [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
    }

    static func le32(_ n: Int) -> [UInt8] {
        [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 24) & 0xFF)]
    }
}

/// Write to a temp file in the same volume, then swap it in (never leaves a half-written song behind).
nonisolated enum MusicFileSwap {
    static func replace(_ url: URL, build: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent(url.lastPathComponent)
        try build(tmp)
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
    }

    /// Copies `src` from `offset` to the end into `out`, 1 MB at a time.
    static func copyTail(of src: URL, from offset: UInt64, into out: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        try input.seek(toOffset: offset)
        while true {
            guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            try out.write(contentsOf: chunk)
        }
    }
}

// MARK: - ID3v2 (MP3 / AAC)

nonisolated enum MusicID3 {
    nonisolated struct Frame {
        var id: String
        var body: Data
    }

    nonisolated struct Tag {
        var frames: [Frame]
        var audioOffset: UInt64
        var version: UInt8
    }

    /// ID3v2.2 three-letter ids → v2.3/2.4 ids (only the ones we edit).
    private static let v22: [String: String] = [
        "TT2": "TIT2", "TP1": "TPE1", "TAL": "TALB", "TP2": "TPE2", "TCO": "TCON",
        "TYE": "TYER", "TRK": "TRCK", "TPA": "TPOS", "ULT": "USLT"
    ]

    /// Frames we rebuild from `MusicTags`; everything else in the old tag is kept as-is.
    private static let replaced: Set<String> = [
        "TIT2", "TPE1", "TALB", "TPE2", "TCON", "TDRC", "TYER", "TDAT", "TIME", "TRDA", "TRCK", "TPOS", "USLT"
    ]

    // MARK: Bytes

    static func synchsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }

    static func unsynchsafe(_ b: [UInt8]) -> Int { b.reduce(0) { ($0 << 7) | Int($1 & 0x7F) } }

    static func deunsync(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            out.append(b[i])
            if b[i] == 0xFF, i + 1 < b.count, b[i + 1] == 0 { i += 2 } else { i += 1 }
        }
        return out
    }

    // MARK: Parse

    static func parse(_ url: URL) -> Tag? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 10), head.count == 10 else { return nil }
        let hb = [UInt8](head)
        guard hb[0] == 0x49, hb[1] == 0x44, hb[2] == 0x33,            // "ID3"
              (2...4).contains(hb[3]),
              hb[6...9].allSatisfy({ $0 < 0x80 }) else { return nil }

        let ver = hb[3]
        let flags = hb[5]
        let size = unsynchsafe(Array(hb[6...9]))
        let footer = ver == 4 && (flags & 0x10) != 0
        let audio = UInt64(10 + size + (footer ? 10 : 0))

        guard let raw = try? h.read(upToCount: size), raw.count == size else {
            return Tag(frames: [], audioOffset: audio, version: ver)
        }
        var body = [UInt8](raw)
        if flags & 0x80 != 0 { body = deunsync(body) }

        var pos = 0
        if flags & 0x40 != 0, ver >= 3, body.count >= 4 {                // extended header
            let ext = ver == 4
                ? unsynchsafe(Array(body[0..<4]))
                : (Int(body[0]) << 24 | Int(body[1]) << 16 | Int(body[2]) << 8 | Int(body[3])) + 4
            pos = min(max(ext, 0), body.count)
        }

        let idLen = ver == 2 ? 3 : 4
        let hdr = ver == 2 ? 6 : 10
        var frames: [Frame] = []

        while pos + hdr <= body.count {
            guard body[pos] != 0 else { break }                            // padding
            let idBytes = Array(body[pos..<(pos + idLen)])
            guard idBytes.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) }) else { break }
            var id = String(decoding: idBytes, as: UTF8.self)

            let sz: Int
            var f1: UInt8 = 0
            switch ver {
            case 2:
                sz = Int(body[pos + 3]) << 16 | Int(body[pos + 4]) << 8 | Int(body[pos + 5])
            case 3:
                sz = Int(body[pos + 4]) << 24 | Int(body[pos + 5]) << 16 | Int(body[pos + 6]) << 8 | Int(body[pos + 7])
                f1 = body[pos + 9]
            default:
                sz = unsynchsafe(Array(body[(pos + 4)..<(pos + 8)]))
                f1 = body[pos + 9]
            }
            let start = pos + hdr
            let end = start + sz
            guard sz >= 0, end <= body.count else { break }
            var data = Array(body[start..<end])
            pos = end

            // Normalise v2.3 / v2.4 frame flags so the body can be re-written verbatim.
            var drop = false
            if ver == 3 {
                if f1 & 0xC0 != 0 { drop = true }                          // compressed / encrypted
                else if f1 & 0x20 != 0, !data.isEmpty { data.removeFirst() } // grouping byte
            } else if ver == 4 {
                if f1 & 0x0C != 0 { drop = true }                          // compressed / encrypted
                else {
                    if f1 & 0x40 != 0, !data.isEmpty { data.removeFirst() }
                    if f1 & 0x01 != 0, data.count >= 4 { data.removeFirst(4) }
                    if f1 & 0x02 != 0 { data = deunsync(data) }
                }
            }
            if drop { continue }

            if ver == 2 {
                guard let mapped = v22[id] else { continue }
                id = mapped
            }
            frames.append(Frame(id: id, body: Data(data)))
        }
        return Tag(frames: frames, audioOffset: audio, version: ver)
    }

    // MARK: Decode

    static func decode(_ bytes: [UInt8], enc: UInt8) -> String {
        let e: String.Encoding
        switch enc {
        case 1:  e = .utf16
        case 2:  e = .utf16BigEndian
        case 3:  e = .utf8
        default: e = .isoLatin1
        }
        return String(data: Data(bytes), encoding: e) ?? String(decoding: bytes, as: UTF8.self)
    }

    static func text(_ f: Frame) -> String {
        let b = [UInt8](f.body)
        guard let enc = b.first else { return "" }
        let s = decode(Array(b.dropFirst()), enc: enc)
        return MusicTagUtil.trim(s.components(separatedBy: "\u{0}").first ?? "")
    }

    /// USLT: encoding(1) language(3) descriptor(terminated) text
    static func lyrics(_ f: Frame) -> String {
        let b = [UInt8](f.body)
        guard b.count > 4 else { return "" }
        let enc = b[0]
        var i = 4
        if enc == 1 || enc == 2 {
            while i + 1 < b.count, !(b[i] == 0 && b[i + 1] == 0) { i += 2 }
            i += 2
        } else {
            while i < b.count, b[i] != 0 { i += 1 }
            i += 1
        }
        guard i <= b.count else { return "" }
        return MusicTagUtil.trim(decode(Array(b[i...]), enc: enc))
    }

    private static func cleanGenre(_ g: String) -> String {
        // "(17)Rock" → "Rock", bare "(17)" → ""
        if let r = g.range(of: #"^\(\d{1,3}\)"#, options: .regularExpression) {
            return MusicTagUtil.trim(String(g[r.upperBound...]))
        }
        return g
    }

    static func readTags(_ url: URL) -> MusicTags {
        var t = MusicTags()
        guard let tag = parse(url) else { return t }
        var tdrc = "", tyer = ""
        for f in tag.frames {
            switch f.id {
            case "TIT2": if t.title.isEmpty { t.title = text(f) }
            case "TPE1": if t.artist.isEmpty { t.artist = text(f) }
            case "TALB": if t.album.isEmpty { t.album = text(f) }
            case "TPE2": if t.albumArtist.isEmpty { t.albumArtist = text(f) }
            case "TCON": if t.genre.isEmpty { t.genre = cleanGenre(text(f)) }
            case "TDRC": if tdrc.isEmpty { tdrc = text(f) }
            case "TYER": if tyer.isEmpty { tyer = text(f) }
            case "TRCK":
                if t.track.isEmpty { (t.track, t.trackTotal) = MusicTagUtil.splitPair(text(f)) }
            case "TPOS": if t.disc.isEmpty { t.disc = text(f) }
            case "USLT": if t.lyrics.isEmpty { t.lyrics = lyrics(f) }
            default: break
            }
        }
        t.year = tdrc.isEmpty ? tyer : tdrc
        return t
    }

    // MARK: Write

    static func write(_ t: MusicTags, artwork: MusicArtworkEdit, to url: URL) throws {
        let old = parse(url)
        var frames = (old?.frames ?? []).filter { !replaced.contains($0.id) }
        if case .keep = artwork {} else { frames.removeAll { $0.id == "APIC" } }

        func addText(_ id: String, _ value: String) {
            let s = MusicTagUtil.trim(value)
            guard !s.isEmpty else { return }
            frames.append(Frame(id: id, body: Data([3]) + Data(s.utf8)))     // 3 = UTF-8
        }

        addText("TIT2", t.title)
        addText("TPE1", t.artist)
        addText("TALB", t.album)
        addText("TPE2", t.albumArtist)
        addText("TCON", t.genre)
        addText("TDRC", t.year)

        let tn = MusicTagUtil.trim(t.track), tt = MusicTagUtil.trim(t.trackTotal)
        if !tn.isEmpty { addText("TRCK", tt.isEmpty ? tn : "\(tn)/\(tt)") }
        addText("TPOS", t.disc)

        let lyrics = MusicTagUtil.trim(t.lyrics)
        if !lyrics.isEmpty {
            // encoding 3, language "eng", empty descriptor, text
            var b = Data([3])
            b.append(contentsOf: Array("eng".utf8))
            b.append(0)
            b.append(Data(lyrics.utf8))
            frames.append(Frame(id: "USLT", body: b))
        }

        if case .replace(let img) = artwork {
            // encoding 0, mime\0, picture type 3 (front cover), description\0, data
            var b = Data([0])
            b.append(contentsOf: Array(MusicTagUtil.mime(img).utf8))
            b.append(0)
            b.append(3)
            b.append(0)
            b.append(img)
            frames.append(Frame(id: "APIC", body: b))
        }

        var body = Data()
        for f in frames {
            body.append(contentsOf: Array(f.id.utf8))
            body.append(contentsOf: synchsafe(f.body.count))
            body.append(contentsOf: [0, 0])
            body.append(f.body)
        }
        body.append(Data(count: 512))                                        // padding

        var header = Data([0x49, 0x44, 0x33, 4, 0, 0])                       // "ID3" v2.4.0, no flags
        header.append(contentsOf: synchsafe(body.count))

        let audioOffset = old?.audioOffset ?? 0
        try MusicFileSwap.replace(url) { tmp in
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let out = try FileHandle(forWritingTo: tmp)
            defer { try? out.close() }
            try out.write(contentsOf: header)
            try out.write(contentsOf: body)
            try MusicFileSwap.copyTail(of: url, from: audioOffset, into: out)
        }
    }
}

// MARK: - FLAC (Vorbis comment + PICTURE)

nonisolated enum MusicFLAC {
    nonisolated struct Block {
        var type: UInt8
        var data: Data
    }

    nonisolated struct File {
        var blocks: [Block]
        var audioOffset: UInt64
    }

    private static let replacedKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "GENRE", "DATE", "YEAR",
        "TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS", "DISCNUMBER", "LYRICS", "UNSYNCEDLYRICS"
    ]

    /// Comments that hold a picture as Base64.
    static let pictureKeys: Set<String> = ["METADATA_BLOCK_PICTURE", "COVERART"]

    static func parse(_ url: URL) -> File? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        // An ID3 tag can stand in front of the song.
        if let start = try? h.read(upToCount: 10), start.count == 10 {
            let b = [UInt8](start)
            var skip = 0
            if b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 {
                skip = 10 + MusicID3.unsynchsafe(Array(b[6..<10])) + (b[5] & 0x10 != 0 ? 10 : 0)
            }
            guard (try? h.seek(toOffset: UInt64(skip))) != nil else { return nil }
        }
        guard let magic = try? h.read(upToCount: 4), [UInt8](magic) == [0x66, 0x4C, 0x61, 0x43] else { return nil }  // "fLaC"
        var blocks: [Block] = []
        while true {
            guard let hd = try? h.read(upToCount: 4), hd.count == 4 else { return nil }
            let b = [UInt8](hd)
            let isLast = b[0] & 0x80 != 0
            let type = b[0] & 0x7F
            let len = Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            guard let data = try? h.read(upToCount: len), data.count == len else { return nil }
            blocks.append(Block(type: type, data: data))
            if isLast { break }
        }
        guard let off = try? h.offset() else { return nil }
        return File(blocks: blocks, audioOffset: off)
    }

    /// (vendor, [(KEY, value)])
    static func parseComment(_ d: Data) -> (String, [(String, String)]) {
        let b = [UInt8](d)
        func le(_ p: Int) -> Int? {
            guard p + 4 <= b.count else { return nil }
            return Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24
        }
        var p = 0
        guard let vlen = le(p), p + 4 + vlen <= b.count else { return ("", []) }
        let vendor = String(decoding: b[(p + 4)..<(p + 4 + vlen)], as: UTF8.self)
        p += 4 + vlen
        guard let count = le(p) else { return (vendor, []) }
        p += 4
        var out: [(String, String)] = []
        for _ in 0..<count {
            guard let l = le(p), p + 4 + l <= b.count else { break }
            let s = String(decoding: b[(p + 4)..<(p + 4 + l)], as: UTF8.self)
            p += 4 + l
            if let eq = s.firstIndex(of: "=") {
                out.append((String(s[..<eq]), String(s[s.index(after: eq)...])))
            }
        }
        return (vendor, out)
    }

    static func readTags(_ url: URL) -> MusicTags {
        var t = MusicTags()
        guard let f = parse(url), let c = f.blocks.first(where: { $0.type == 4 }) else { return t }
        for (k, v) in parseComment(c.data).1 {
            let val = MusicTagUtil.trim(v)
            switch k.uppercased() {
            case "TITLE":        if t.title.isEmpty { t.title = val }
            case "ARTIST":       if t.artist.isEmpty { t.artist = val }
            case "ALBUM":        if t.album.isEmpty { t.album = val }
            case "ALBUMARTIST":  if t.albumArtist.isEmpty { t.albumArtist = val }
            case "GENRE":        if t.genre.isEmpty { t.genre = val }
            case "DATE", "YEAR": if t.year.isEmpty { t.year = val }
            case "TRACKNUMBER":
                let (a, b) = MusicTagUtil.splitPair(val)
                if t.track.isEmpty { t.track = a }
                if t.trackTotal.isEmpty { t.trackTotal = b }
            case "TRACKTOTAL", "TOTALTRACKS": if t.trackTotal.isEmpty { t.trackTotal = val }
            case "DISCNUMBER":   if t.disc.isEmpty { t.disc = val }
            case "LYRICS", "UNSYNCEDLYRICS": if t.lyrics.isEmpty { t.lyrics = val }
            default: break
            }
        }
        return t
    }

    private static func dimensions(_ d: Data) -> (Int, Int) {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int else { return (0, 0) }
        return (w, h)
    }

    private static func pictureBlock(_ img: Data) -> Data {
        let mime = Array(MusicTagUtil.mime(img).utf8)
        let (w, h) = dimensions(img)
        var out = Data()
        out.append(contentsOf: MusicTagUtil.be32(3))               // front cover
        out.append(contentsOf: MusicTagUtil.be32(mime.count))
        out.append(contentsOf: mime)
        out.append(contentsOf: MusicTagUtil.be32(0))               // description length
        out.append(contentsOf: MusicTagUtil.be32(w))
        out.append(contentsOf: MusicTagUtil.be32(h))
        out.append(contentsOf: MusicTagUtil.be32(24))              // colour depth
        out.append(contentsOf: MusicTagUtil.be32(0))               // palette size (not indexed)
        out.append(contentsOf: MusicTagUtil.be32(img.count))
        out.append(img)
        return out
    }

    private static func commentBlock(vendor: String, entries: [(String, String)]) -> Data {
        var out = Data()
        let v = Array(vendor.utf8)
        out.append(contentsOf: MusicTagUtil.le32(v.count))
        out.append(contentsOf: v)
        out.append(contentsOf: MusicTagUtil.le32(entries.count))
        for (k, val) in entries {
            let e = Array("\(k)=\(val)".utf8)
            out.append(contentsOf: MusicTagUtil.le32(e.count))
            out.append(contentsOf: e)
        }
        return out
    }

    static func write(_ t: MusicTags, artwork: MusicArtworkEdit, to url: URL) throws {
        guard let f = parse(url) else { throw MusicTagError.invalid("Not a valid FLAC file.") }
        guard let streamInfo = f.blocks.first(where: { $0.type == 0 }) else {
            throw MusicTagError.invalid("FLAC stream info is missing.")
        }

        var vendor = "Grim"
        var entries: [(String, String)] = []
        if let c = f.blocks.first(where: { $0.type == 4 }) {
            let parsed = parseComment(c.data)
            if !parsed.0.isEmpty { vendor = parsed.0 }
            entries = parsed.1.filter { !replacedKeys.contains($0.0.uppercased()) }
        }

        func add(_ key: String, _ value: String) {
            let s = MusicTagUtil.trim(value)
            if !s.isEmpty { entries.append((key, s)) }
        }
        add("TITLE", t.title)
        add("ARTIST", t.artist)
        add("ALBUM", t.album)
        add("ALBUMARTIST", t.albumArtist)
        add("GENRE", t.genre)
        add("DATE", t.year)
        add("TRACKNUMBER", t.track)
        add("TRACKTOTAL", t.trackTotal)
        add("DISCNUMBER", t.disc)
        add("LYRICS", t.lyrics)

        var keepPictures = true
        if case .keep = artwork {} else { keepPictures = false }
        if !keepPictures { entries.removeAll { pictureKeys.contains($0.0.uppercased()) } }

        var blocks: [Block] = [streamInfo]
        for b in f.blocks where b.type != 0 && b.type != 1 && b.type != 4 {
            if b.type == 6 && !keepPictures { continue }
            blocks.append(b)
        }
        blocks.append(Block(type: 4, data: commentBlock(vendor: vendor, entries: entries)))
        if case .replace(let img) = artwork { blocks.append(Block(type: 6, data: pictureBlock(img))) }
        blocks.append(Block(type: 1, data: Data(count: 2048)))             // padding, last

        var header = Data([0x66, 0x4C, 0x61, 0x43])
        for (i, b) in blocks.enumerated() {
            guard b.data.count < (1 << 24) else { throw MusicTagError.failed("A tag block is too large (cover art?).") }
            let last: UInt8 = i == blocks.count - 1 ? 0x80 : 0
            header.append(last | b.type)
            header.append(contentsOf: [UInt8((b.data.count >> 16) & 0xFF),
                                       UInt8((b.data.count >> 8) & 0xFF),
                                       UInt8(b.data.count & 0xFF)])
            header.append(b.data)
        }

        let audioOffset = f.audioOffset
        try MusicFileSwap.replace(url) { tmp in
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let out = try FileHandle(forWritingTo: tmp)
            defer { try? out.close() }
            try out.write(contentsOf: header)
            try MusicFileSwap.copyTail(of: url, from: audioOffset, into: out)
        }
    }
}

// MARK: - M4A / MP4 (iTunes atoms via AVFoundation)

nonisolated enum MusicMP4Tags {
    private static let textIDs: [AVMetadataIdentifier] = [
        .iTunesMetadataSongName, .iTunesMetadataArtist, .iTunesMetadataAlbum, .iTunesMetadataAlbumArtist,
        .iTunesMetadataUserGenre, .iTunesMetadataReleaseDate, .iTunesMetadataLyrics
    ]
    private static let numberIDs: [AVMetadataIdentifier] = [.iTunesMetadataTrackNumber, .iTunesMetadataDiscNumber]

    private static func string(_ item: AVMetadataItem) async -> String {
        MusicTagUtil.trim((try? await item.load(.stringValue)) ?? "")
    }

    static func read(_ url: URL) async -> MusicTags {
        var t = MusicTags()
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return t }
        for item in items {
            guard let id = item.identifier else { continue }
            switch id {
            case .iTunesMetadataSongName:    if t.title.isEmpty { t.title = await string(item) }
            case .iTunesMetadataArtist:      if t.artist.isEmpty { t.artist = await string(item) }
            case .iTunesMetadataAlbum:       if t.album.isEmpty { t.album = await string(item) }
            case .iTunesMetadataAlbumArtist: if t.albumArtist.isEmpty { t.albumArtist = await string(item) }
            case .iTunesMetadataUserGenre:   if t.genre.isEmpty { t.genre = await string(item) }
            case .iTunesMetadataReleaseDate: if t.year.isEmpty { t.year = await string(item) }
            case .iTunesMetadataLyrics:      if t.lyrics.isEmpty { t.lyrics = await string(item) }
            case .iTunesMetadataTrackNumber:
                // trkn: 0 0 trackHi trackLo totalHi totalLo 0 0
                if let d = try? await item.load(.dataValue), d.count >= 6 {
                    let b = [UInt8](d)
                    let n = Int(b[2]) << 8 | Int(b[3]), total = Int(b[4]) << 8 | Int(b[5])
                    if n > 0 { t.track = String(n) }
                    if total > 0 { t.trackTotal = String(total) }
                }
            case .iTunesMetadataDiscNumber:
                // disk: 0 0 discHi discLo totalHi totalLo
                if let d = try? await item.load(.dataValue), d.count >= 6 {
                    let b = [UInt8](d)
                    let n = Int(b[2]) << 8 | Int(b[3]), total = Int(b[4]) << 8 | Int(b[5])
                    if n > 0 { t.disc = total > 0 ? "\(n)/\(total)" : String(n) }
                }
            default: break
            }
        }
        return t
    }

    private static func textItem(_ id: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem? {
        let s = MusicTagUtil.trim(value)
        guard !s.isEmpty else { return nil }
        let m = AVMutableMetadataItem()
        m.identifier = id
        m.dataType = kCMMetadataBaseDataType_UTF8 as String
        m.value = s as NSString
        m.extendedLanguageTag = "und"
        return m
    }

    private static func pairItem(_ id: AVMetadataIdentifier, _ n: Int, _ total: Int) -> AVMutableMetadataItem? {
        guard n > 0 else { return nil }
        var b = [UInt8](repeating: 0, count: 8)
        b[2] = UInt8((n >> 8) & 0xFF);     b[3] = UInt8(n & 0xFF)
        b[4] = UInt8((total >> 8) & 0xFF); b[5] = UInt8(total & 0xFF)
        let m = AVMutableMetadataItem()
        m.identifier = id
        m.dataType = kCMMetadataBaseDataType_RawData as String
        m.value = Data(b) as NSData
        return m
    }

    static func write(_ t: MusicTags, artwork: MusicArtworkEdit, to url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let existing = (try? await asset.load(.metadata)) ?? []

        var drop = Set((textIDs + numberIDs).map(\.rawValue))
        var keepArt = true
        if case .keep = artwork {} else { keepArt = false }
        if !keepArt { drop.insert(AVMetadataIdentifier.iTunesMetadataCoverArt.rawValue) }

        var items: [AVMetadataItem] = existing.filter { item in
            guard let id = item.identifier?.rawValue else { return true }
            return !drop.contains(id)
        }

        let pairs: [(AVMetadataIdentifier, String)] = [
            (.iTunesMetadataSongName, t.title), (.iTunesMetadataArtist, t.artist),
            (.iTunesMetadataAlbum, t.album), (.iTunesMetadataAlbumArtist, t.albumArtist),
            (.iTunesMetadataUserGenre, t.genre), (.iTunesMetadataReleaseDate, t.year),
            (.iTunesMetadataLyrics, MusicTagUtil.trim(t.lyrics))
        ]
        for (id, v) in pairs { if let m = textItem(id, v) { items.append(m) } }

        if let m = pairItem(.iTunesMetadataTrackNumber, Int(MusicTagUtil.trim(t.track)) ?? 0,
                            Int(MusicTagUtil.trim(t.trackTotal)) ?? 0) { items.append(m) }
        let (d, dt) = MusicTagUtil.splitPair(t.disc)
        if let m = pairItem(.iTunesMetadataDiscNumber, Int(d) ?? 0, Int(dt) ?? 0) { items.append(m) }

        if case .replace(let img) = artwork {
            let m = AVMutableMetadataItem()
            m.identifier = .iTunesMetadataCoverArt
            m.dataType = (MusicTagUtil.isPNG(img) ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            m.value = img as NSData
            items.append(m)
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw MusicTagError.failed("Couldn't open this file for editing.")
        }
        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent(url.lastPathComponent)
        let type: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .m4a
        session.metadata = items

        if #available(iOS 18.0, *) {
            try await session.export(to: tmp, as: type)
        } else {
            session.outputURL = tmp
            session.outputFileType = type
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { c.resume() }
            }
            guard session.status == .completed else {
                throw session.error ?? MusicTagError.failed("Export failed.")
            }
        }
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
    }
}
