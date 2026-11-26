//
//  RSSFeedService.swift
//  Retrieval — RSS 2.0 / Atom feeds (free, no key). Items carry real publication dates.
//
//  Default feeds are publisher feeds intended for machine reading. They are user-editable in
//  Settings; any feed that moves or fails is reported, not silently skipped.
//

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

final class RSSFeedService: @unchecked Sendable {

    struct Feed: Codable, Equatable, Identifiable, Sendable {
        var id: String { url.absoluteString }
        var name: String
        var url: URL
        var topics: [InformationCategory]
        var authority: SourceAuthority
        var enabled: Bool = true
    }

    struct Item: Equatable, Sendable {
        var feed: String
        var title: String
        var link: URL?
        var summary: String
        var published: Date?
        var updated: Date?
    }

    /// Verify these in Settings if a feed stops working; publishers occasionally move them.
    static let defaultFeeds: [Feed] = [
        Feed(name: "Apple Developer News", url: URL(string: "https://developer.apple.com/news/rss/news.rss")!,
             topics: [.technicalDocs, .softwareVersions], authority: .official),
        Feed(name: "Apple Developer Releases", url: URL(string: "https://developer.apple.com/news/releases/rss/releases.rss")!,
             topics: [.softwareVersions], authority: .official),
        Feed(name: "Swift.org Blog", url: URL(string: "https://www.swift.org/atom.xml")!,
             topics: [.technicalDocs, .softwareVersions], authority: .official),
        Feed(name: "BBC News – World", url: URL(string: "https://feeds.bbci.co.uk/news/world/rss.xml")!,
             topics: [.breakingNews], authority: .reputable),
        Feed(name: "NPR News", url: URL(string: "https://feeds.npr.org/1001/rss.xml")!,
             topics: [.breakingNews], authority: .reputable),
    ]

    private let fetcher: PageFetching

    init(fetcher: PageFetching) { self.fetcher = fetcher }

    func items(from feed: Feed) async throws -> [Item] {
        let raw = try await fetcher.fetchRaw(feed.url, accept: "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8",
                                             respectRobots: true)
        return Self.parse(raw.data, feedName: feed.name)
    }

    // MARK: Parsing

    static func parse(_ data: Data, feedName: String) -> [Item] {
        let delegate = FeedParserDelegate(feedName: feedName)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false          // no XXE
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    /// Items whose title or summary match the keywords (all items when there are no keywords), newest first.
    static func filter(_ items: [Item], keywords: [String], newerThan cutoff: Date?, limit: Int) -> [Item] {
        let lowered = keywords.map { $0.lowercased() }
        let matched = items.filter { item in
            if let cutoff, let d = item.published ?? item.updated, d < cutoff { return false }
            guard !lowered.isEmpty else { return true }
            let hay = (item.title + " " + item.summary).lowercased()
            return lowered.contains { hay.contains($0) }
        }
        let scored = matched.map { item -> (Item, Int) in
            let hay = (item.title + " " + item.summary).lowercased()
            return (item, lowered.filter { hay.contains($0) }.count)
        }
        return scored.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return ($0.0.published ?? .distantPast) > ($1.0.published ?? .distantPast)
        }.prefix(limit).map(\.0)
    }
}

private final class FeedParserDelegate: NSObject, XMLParserDelegate {
    let feedName: String
    var items: [RSSFeedService.Item] = []

    private var inItem = false
    private var element = ""
    private var title = "", link = "", summary = "", published = "", updated = ""
    private var buffer = ""

    init(feedName: String) { self.feedName = feedName }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        let n = name.lowercased()
        if n == "item" || n == "entry" {
            inItem = true
            title = ""; link = ""; summary = ""; published = ""; updated = ""
        }
        element = n
        buffer = ""
        // Atom: <link href="…" rel="alternate"/>
        if inItem, n == "link", let href = attributes["href"], (attributes["rel"] ?? "alternate") == "alternate", link.isEmpty {
            link = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        buffer += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let n = name.lowercased()
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inItem else { return }
        switch n {
        case "title":                                   title = value
        case "link" where link.isEmpty && !value.isEmpty: link = value
        case "description", "summary", "content":       if summary.isEmpty { summary = value }
        case "pubdate", "published", "dc:date", "date":  published = value
        case "updated", "lastbuilddate":                updated = value
        case "item", "entry":
            inItem = false
            let cleanTitle = ContentSanitizer.sanitizeHTML(title, limit: 300).text
            guard !cleanTitle.isEmpty else { return }
            items.append(RSSFeedService.Item(
                feed: feedName,
                title: cleanTitle,
                link: URL(string: link),
                summary: ContentSanitizer.sanitizeHTML(summary, limit: 800).text,
                published: PublicationDateExtractor.parseDate(published),
                updated: PublicationDateExtractor.parseDate(updated)))
        default: break
        }
        buffer = ""
    }
}
