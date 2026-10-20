//
//  ClipEntry.swift
//  Grim
//
//  Cloud Clipboard — wire models. Shapes match the website (public/js/clipboard.js):
//    entry:  { id, text, title?, ts (ms since 1970), pinned?, folderId? }
//    folder: { id, name }
//  Decoding is lenient: older notes may lack title / pinned / folderId, and the
//  website deletes `folderId` (instead of blanking it) when a note moves to MAIN.
//  Missing values are normalised so the UI never deals with optionals:
//    title "" · pinned false · folderId "" (= MAIN).
//

import Foundation

struct ClipEntry: Codable, Equatable, Identifiable {
    var id:       String
    var title:    String
    var text:     String
    var ts:       Double      // milliseconds since 1970 (the web uses Date.now())
    var pinned:   Bool
    var folderId: String      // "" = MAIN

    private enum CodingKeys: String, CodingKey { case id, title, text, ts, pinned, folderId }

    init(id: String, title: String = "", text: String, ts: Double,
         pinned: Bool = false, folderId: String = "") {
        self.id = id; self.title = title; self.text = text
        self.ts = ts; self.pinned = pinned; self.folderId = folderId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) {
            id = s
        } else if let n = try? c.decode(Double.self, forKey: .id), n.isFinite {
            id = String(Int64(n))
        } else {
            id = UUID().uuidString
        }
        title    = (try? c.decode(String.self, forKey: .title))    ?? ""
        text     = (try? c.decode(String.self, forKey: .text))     ?? ""
        ts       = (try? c.decode(Double.self, forKey: .ts))       ?? 0
        pinned   = (try? c.decode(Bool.self,   forKey: .pinned))   ?? false
        folderId = (try? c.decode(String.self, forKey: .folderId)) ?? ""
    }

    var date: Date { Date(timeIntervalSince1970: ts / 1000) }

    /// What a tap puts on the pasteboard: the note text (or the title for title-only notes).
    var copyText: String { text.isEmpty ? title : text }
}

struct ClipFolder: Codable, Equatable, Identifiable {
    var id:   String
    var name: String

    private enum CodingKeys: String, CodingKey { case id, name }

    init(id: String, name: String) { self.id = id; self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) {
            id = s
        } else if let n = try? c.decode(Double.self, forKey: .id), n.isFinite {
            id = String(Int64(n))
        } else {
            id = UUID().uuidString
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

/// One successful fetch. This is also exactly what the offline cache stores.
struct ClipboardSnapshot: Codable, Equatable {
    var entries: [ClipEntry]
    var folders: [ClipFolder]
    var savedAt: Date
}
