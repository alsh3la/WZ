//
//  SharedInbox+Bookmarks.swift
//  Add to BOTH targets (Grim and ShareExtension), next to SharedInbox.swift.
//
//  Lets the share extension stage links for the app to save as bookmarks
//  (picked up via grim://bookmarks), the same way terminal text is staged.
//

import Foundation

extension SharedInbox {

    private static let bookmarksFileName = "bookmarks-input.json"

    /// Every http(s) link in `text`, in order, without duplicates.
    static func extractURLs(from text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        var urls: [URL] = []
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if seen.insert(url.absoluteString).inserted { urls.append(url) }
        }
        return urls
    }

    /// A place or a route in Google Maps or Apple Maps.
    static func isMapLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if ["maps.app.goo.gl", "maps.apple.com", "maps.apple"].contains(host) { return true }
        let inMaps = url.path == "/maps" || url.path.hasPrefix("/maps/")
        if host == "goo.gl" { return inMaps }
        let google = #"^([a-z]+\.)?google\.[a-z]{2,3}(\.[a-z]{2})?$"#
        guard host.range(of: google, options: .regularExpression) != nil else { return false }
        return inMaps || host.hasPrefix("maps.")
    }

    /// Extension side: queue links for the app. Several shares before the app opens accumulate.
    static func stageBookmarks(_ urls: [URL]) throws {
        guard let root = inboxRoot else { throw SharedInboxError.noAppGroup }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(bookmarksFileName)
        var all = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: file))) ?? []
        all.append(contentsOf: urls.map(\.absoluteString))
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
    }

    /// App side: returns the queued links (if any) and deletes the queue.
    static func takeBookmarkURLs() -> [URL] {
        guard let file = inboxRoot?.appendingPathComponent(bookmarksFileName),
              let data = try? Data(contentsOf: file) else { return [] }
        try? FileManager.default.removeItem(at: file)
        let strings = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        return strings.compactMap { URL(string: $0) }
    }
}
