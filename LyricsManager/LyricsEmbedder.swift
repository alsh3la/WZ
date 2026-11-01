//
//  LyricsEmbedder.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  LyricsEmbedder.swift
//  Grim
//
//  Writes corrected LRC lyrics into a song.
//   - MP3: ID3v2 USLT frame (other frames and the audio are kept as-is).
//          MusicLyricsStore already reads LRC out of USLT.
//   - Other formats (m4a / flac / wav / aac) or exotic ID3 tags:
//          "Song.lrc" sidecar next to the file, which MusicLyricsStore reads first.
//

import Foundation

enum LyricsEmbedder {
    enum Outcome {
        case embedded(URL)   // USLT frame written into the MP3
        case sidecar(URL)    // Song.lrc written next to the file
    }

    enum EmbedError: Error { case unsupportedTag, unreadable }

    static func embed(_ lrc: String, into url: URL) throws -> Outcome {
        if url.pathExtension.lowercased() == "mp3" {
            do {
                try writeUSLT(lrc, to: url)
                return .embedded(url)
            } catch EmbedError.unsupportedTag {
                // fall through to the sidecar
            }
        }
        let side = url.deletingPathExtension().appendingPathExtension("lrc")
        try lrc.write(to: side, atomically: true, encoding: .utf8)
        return .sidecar(side)
    }

    // MARK: ID3v2

    private static func writeUSLT(_ lyrics: String, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)

        var major: UInt8 = 3                 // new tags are written as ID3v2.3
        var kept: [Data] = []
        var audioStart = 0

        if data.count >= 10, data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 {   // "ID3"
            major = data[3]
            let flags = data[5]
            // v2.2, unsynchronised or extended-header tags aren't rewritten.
            guard major == 3 || major == 4, flags & 0xC0 == 0 else { throw EmbedError.unsupportedTag }

            let size = syncsafe(data, 6)
            let footer = (major == 4 && flags & 0x10 != 0) ? 10 : 0
            let end = 10 + size
            audioStart = end + footer
            guard audioStart <= data.count else { throw EmbedError.unreadable }

            var i = 10
            while i + 10 <= end {
                if data[i] == 0 { break }    // padding
                let id = String(decoding: data.subdata(in: i..<(i + 4)), as: UTF8.self)
                let n = major == 4 ? syncsafe(data, i + 4) : bigEndian(data, i + 4)
                let total = 10 + n
                guard i + total <= end else { throw EmbedError.unreadable }
                if id != "USLT" { kept.append(data.subdata(in: i..<(i + total))) }
                i += total
            }
        }

        // USLT: encoding(1) language(3) descriptor text
        var body = Data([0x01])                                   // UTF-16 with BOM
        body.append(contentsOf: Array("XXX".utf8))                // language unknown
        body.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00])         // empty descriptor
        body.append(contentsOf: [0xFF, 0xFE])                     // BOM for the text
        body.append(lyrics.data(using: .utf16LittleEndian) ?? Data())

        var frame = Data("USLT".utf8)
        frame.append(contentsOf: major == 4 ? encodeSyncsafe(body.count) : encodeBigEndian(body.count))
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(body)

        var frames = Data()
        for k in kept { frames.append(k) }
        frames.append(frame)
        frames.append(Data(count: 1024))                          // padding for future edits

        var out = Data("ID3".utf8)
        out.append(contentsOf: [major, 0x00, 0x00])
        out.append(contentsOf: encodeSyncsafe(frames.count))
        out.append(frames)
        out.append(data.subdata(in: audioStart..<data.count))

        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".embed-\(UUID().uuidString).tmp")
        try out.write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    private static func syncsafe(_ d: Data, _ o: Int) -> Int {
        let a = (Int(d[o]) & 0x7F) << 21
        let b = (Int(d[o + 1]) & 0x7F) << 14
        let c = (Int(d[o + 2]) & 0x7F) << 7
        let e = Int(d[o + 3]) & 0x7F
        return a | b | c | e
    }

    private static func bigEndian(_ d: Data, _ o: Int) -> Int {
        let a = Int(d[o]) << 24
        let b = Int(d[o + 1]) << 16
        let c = Int(d[o + 2]) << 8
        let e = Int(d[o + 3])
        return a | b | c | e
    }

    private static func encodeSyncsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }

    private static func encodeBigEndian(_ n: Int) -> [UInt8] {
        [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
    }
}
