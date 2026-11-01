//
//  LyricsReader.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  LyricsReader.swift
//  Grim
//
//  Counterpart of LyricsEmbedder: reads lyrics already stored with a song.
//   1. "Song.lrc" sidecar next to the file
//   2. MP3: ID3v2.2 / 2.3 / 2.4 USLT (ULT) frame
//   3. Other formats (m4a ...): AVAsset lyrics metadata
//

import Foundation
import AVFoundation

enum LyricsReader {
    static func read(from url: URL) async -> String? {
        // 1. Sidecar
        let side = url.deletingPathExtension().appendingPathExtension("lrc")
        if let s = try? String(contentsOf: side, encoding: .utf8), clean(s) != nil {
            return clean(s)
        }

        // 2. ID3 USLT
        if url.pathExtension.lowercased() == "mp3", let s = id3Lyrics(url) {
            return s
        }

        // 3. AVAsset metadata
        let asset = AVURLAsset(url: url)
        if let s = try? await asset.load(.lyrics), let c = clean(s) {
            return c
        }
        return nil
    }

    // MARK: ID3v2

    private static func id3Lyrics(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { return nil }

        let major = Int(data[3])
        let flags = data[5]
        guard (2...4).contains(major) else { return nil }

        let end = min(10 + syncsafe(data, 6), data.count)
        guard end > 10 else { return nil }
        var tag = Data(data[10..<end])
        if flags & 0x80 != 0 { tag = deunsync(tag) }

        var i = 0
        if major >= 3, flags & 0x40 != 0, tag.count >= 4 {          // extended header
            i = major == 4 ? syncsafe(tag, 0) : be32(tag, 0) + 4
        }

        let idLen = major == 2 ? 3 : 4
        let hdr = major == 2 ? 6 : 10
        var best: String?

        while i + hdr <= tag.count {
            if tag[i] == 0 { break }                                // padding
            let id = String(decoding: tag[i..<(i + idLen)], as: UTF8.self)
            let n: Int
            switch major {
            case 2: n = Int(tag[i + 3]) << 16 | Int(tag[i + 4]) << 8 | Int(tag[i + 5])
            case 4: n = syncsafe(tag, i + 4)
            default: n = be32(tag, i + 4)
            }
            let start = i + hdr
            let stop = start + n
            guard stop <= tag.count else { break }

            if (id == "USLT" || id == "ULT"), n > 4,
               let text = decodeUSLT(Data(tag[start..<stop])), text.count > (best?.count ?? 0) {
                best = text
            }
            i = stop
        }
        return best
    }

    /// USLT: encoding(1) language(3) descriptor(terminated) text
    private static func decodeUSLT(_ body: Data) -> String? {
        guard body.count > 4 else { return nil }
        let enc = body[0]
        var p = 4

        if enc == 1 || enc == 2 {
            var q = 4
            while q + 1 < body.count {
                if body[q] == 0 && body[q + 1] == 0 { p = q + 2; break }
                q += 2
            }
        } else {
            if let z = body[4...].firstIndex(of: 0) { p = z + 1 }
        }
        guard p <= body.count else { return nil }
        let raw = Data(body[p...])

        let text: String?
        switch enc {
        case 0:  text = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1)
        case 1:  text = String(data: raw, encoding: .utf16)
        case 2:  text = String(data: raw, encoding: .utf16BigEndian)
        default: text = String(data: raw, encoding: .utf8)
        }
        return text.flatMap(clean)
    }

    // MARK: Helpers

    private static func clean(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return t.isEmpty ? nil : t
    }

    private static func deunsync(_ d: Data) -> Data {
        var out = Data()
        out.reserveCapacity(d.count)
        var i = 0
        while i < d.count {
            out.append(d[i])
            if d[i] == 0xFF, i + 1 < d.count, d[i + 1] == 0x00 { i += 1 }
            i += 1
        }
        return out
    }

    private static func syncsafe(_ d: Data, _ o: Int) -> Int {
        guard o + 4 <= d.count else { return 0 }
        return (Int(d[o]) & 0x7F) << 21 | (Int(d[o + 1]) & 0x7F) << 14
             | (Int(d[o + 2]) & 0x7F) << 7 | (Int(d[o + 3]) & 0x7F)
    }

    private static func be32(_ d: Data, _ o: Int) -> Int {
        guard o + 4 <= d.count else { return 0 }
        return Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3])
    }
}
