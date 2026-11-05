//
//  LibrarySearch.swift
//  Deep search: file and folder names in every subfolder, plus the text inside
//  text and code files (txt, md, json, swift, js, py, srt, ...).
//

import SwiftUI

nonisolated struct LibrarySearchHit: Identifiable, Hashable, Sendable {
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    let relPath: String      // parent folder, relative to the folder being searched ("" = here)
    let nameMatch: Bool
    let line: Int?           // 1-based line of the first content match
    let snippet: String?     // text around the first content match
    let matchCount: Int      // number of matching lines in the file

    var id: URL { url }
}

/// Parsed search box text. Terms are separated by " OR ". A term like ".txt" or "*.pdf" matches by
/// file extension; any other term is a plain substring (name + file contents).
/// Example: ".txt OR *.pdf OR notes"
nonisolated struct LibraryQuery: Sendable {
    let exts: Set<String>
    let texts: [String]

    init(_ raw: String) {
        var e = Set<String>()
        var t: [String] = []
        for part in raw.components(separatedBy: " OR ") {
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { continue }
            var ext: String?
            if p.hasPrefix("*.") { ext = String(p.dropFirst(2)) }
            else if p.hasPrefix("."), p.count > 1 { ext = String(p.dropFirst()) }
            if let x = ext, !x.isEmpty, !x.contains(where: { $0 == "*" || $0 == " " || $0 == "/" }) {
                e.insert(x.lowercased())
            } else {
                t.append(p)
            }
        }
        exts = e
        texts = t
    }

    var isEmpty: Bool { exts.isEmpty && texts.isEmpty }
    /// Terms to highlight in a file name.
    var nameTerms: [String] { texts + exts.map { "." + $0 } }

    func matchesName(_ name: String, isDirectory: Bool) -> Bool {
        if texts.contains(where: { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) { return true }
        return !isDirectory && exts.contains((name as NSString).pathExtension.lowercased())
    }
}

nonisolated enum LibrarySearch {
    static let maxContentBytes = 2 * 1024 * 1024
    static let maxHits = 400
    private static let compare: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Extensions whose contents are searched. Files with no extension are checked for binary data instead.
    private static let textExtensions: Set<String> = [
        "txt", "md", "json", "log", "csv", "xml", "plist", "yml", "yaml", "toml", "ini", "conf",
        "srt", "vtt", "ass", "ssa", "lrc",
        "swift", "js", "ts", "jsx", "tsx", "css", "html", "htm", "py", "sh", "c", "h", "m", "mm", "cpp", "hpp",
        "java", "kt", "go", "rs", "rb", "php", "sql", "gpc", "strings", "gradle", "env", "cfg"
    ]

    static func run(root: URL, query rawQuery: String) -> [LibrarySearchHit] {
        let query = LibraryQuery(rawQuery)
        guard !query.isEmpty else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles]) else { return [] }
        let rootPath = root.resolvingSymlinksInPath().path
        var out: [LibrarySearchHit] = []

        for case let url as URL in walker {
            if Task.isCancelled || out.count >= maxHits { break }
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory ?? false
            let size = Int64(v?.fileSize ?? 0)

            let nameMatch = query.matchesName(url.lastPathComponent, isDirectory: isDir)
            var line: Int?
            var snippet: String?
            var count = 0
            if !isDir, !query.texts.isEmpty, size > 0, size <= Int64(maxContentBytes), isTextLike(url) {
                (line, snippet, count) = scan(url, query.texts)
            }
            guard nameMatch || count > 0 else { continue }

            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
            var rel = parent.hasPrefix(rootPath) ? String(parent.dropFirst(rootPath.count)) : ""
            rel = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            out.append(LibrarySearchHit(url: url, isDirectory: isDir, size: size, modified: v?.contentModificationDate,
                                        relPath: rel, nameMatch: nameMatch, line: line, snippet: snippet, matchCount: count))
        }

        return out.sorted {
            if $0.nameMatch != $1.nameMatch { return $0.nameMatch }
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    private static func isTextLike(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty || textExtensions.contains(ext)
    }

    private static func scan(_ url: URL, _ terms: [String]) -> (Int?, String?, Int) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return (nil, nil, 0) }
        if data.prefix(4096).contains(0) { return (nil, nil, 0) }          // binary
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return (nil, nil, 0)
        }
        var firstLine: Int?
        var snippet: String?
        var count = 0
        var n = 0
        text.enumerateLines { line, stop in
            n += 1
            if n % 2000 == 0, Task.isCancelled { stop = true; return }
            for term in terms {
                if let r = line.range(of: term, options: compare) {
                    count += 1
                    if firstLine == nil { firstLine = n; snippet = makeSnippet(line, r) }
                    if count >= 500 { stop = true }
                    break
                }
            }
        }
        return (firstLine, snippet, count)
    }

    private static func makeSnippet(_ line: String, _ r: Range<String.Index>) -> String {
        let lower = line.index(r.lowerBound, offsetBy: -40, limitedBy: line.startIndex) ?? line.startIndex
        let upper = line.index(r.upperBound, offsetBy: 80, limitedBy: line.endIndex) ?? line.endIndex
        var s = String(line[lower..<upper]).trimmingCharacters(in: .whitespaces)
        if lower > line.startIndex { s = "…" + s }
        if upper < line.endIndex { s += "…" }
        return s
    }
}

// MARK: - Result row

struct LibrarySearchRow: View {
    let entry: LibraryEntry
    let hit: LibrarySearchHit
    let query: String
    private var parsed: LibraryQuery { LibraryQuery(query) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            LibraryTile(entry: entry, side: 46, iconSize: 19, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.highlight(entry.name, terms: parsed.nameTerms))
                    .font(.system(size: 16, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Text(hit.relPath.isEmpty ? "This folder" : hit.relPath)
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1).truncationMode(.head)
                if let snippet = hit.snippet {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("L\(hit.line ?? 0)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(LibraryTheme.accentSoft)
                        Text(Self.highlight(snippet, terms: parsed.texts))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.82))
                            .lineLimit(2)
                    }
                    .padding(.top, 2)
                    if hit.matchCount > 1 {
                        Text("\(hit.matchCount) matching lines")
                            .font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            if entry.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
                    .padding(.top, 4)
            }
        }
        .contentShape(Rectangle())
    }

    static func highlight(_ text: String, _ query: String) -> AttributedString {
        highlight(text, terms: LibraryQuery(query).nameTerms)
    }

    static func highlight(_ text: String, terms: [String]) -> AttributedString {
        var a = AttributedString(text)
        for term in terms where !term.isEmpty {
            var from = text.startIndex
            while from < text.endIndex,
                  let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex),
                  let ar = Range(r, in: a) {
                a[ar].foregroundColor = LibraryTheme.accentSoft
                a[ar].backgroundColor = LibraryTheme.accent.opacity(0.28)
                from = r.upperBound
            }
        }
        return a
    }
}
