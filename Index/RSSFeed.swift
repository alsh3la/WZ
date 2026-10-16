//
//  RSSFeed.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  RSSFeedEngine.swift
//  Wz
//
//  RSS / Atom feed engine. Fetches + parses feeds, remembers which articles
//  it has already seen, and pushes new ones into the Inbox as `.rss` items.
//  Includes the "RSS Feeds" management sheet used from InboxView.
//

import SwiftUI
import SafariServices

// MARK: - Models

struct RSSFeed: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
    var addedAt = Date()
}

struct RSSArticle: Sendable {
    let id: String
    let title: String
    let link: String
    let summary: String
    let date: Date?
    /// Full body as delivered by the feed (content:encoded / content, else description).
    let html: String
    let author: String
    let imageURL: String?
}

struct RSSParsedFeed: Sendable {
    var title = ""
    var articles: [RSSArticle] = []
}

enum RSSError: LocalizedError {
    case invalidURL, duplicate, notAFeed, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "That's not a valid feed URL."
        case .duplicate: return "That feed is already added."
        case .notAFeed: return "No RSS or Atom feed found at that URL."
        case .http(let code): return "The server returned HTTP \(code)."
        }
    }
}

// MARK: - Engine

@MainActor
final class RSSFeedEngine: ObservableObject {
    static let shared = RSSFeedEngine()

    @Published private(set) var feeds: [RSSFeed] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var lastError: String?

    private let feedsKey = "rss_feeds_v1"
    private let seenKey = "rss_seen_v1"
    private let lastKey = "rss_last_refresh"
    private let maxSeen = 4000
    private let perRefreshCap = 20
    private let seedCount = 5

    private var seenList: [String] = []
    private var seenSet: Set<String> = []

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: feedsKey),
           let decoded = try? JSONDecoder().decode([RSSFeed].self, from: data) {
            feeds = decoded
        }
        seenList = d.stringArray(forKey: seenKey) ?? []
        seenSet = Set(seenList)
        lastRefresh = d.object(forKey: lastKey) as? Date
    }

    // MARK: Feed management

    func addFeed(_ input: String) async throws {
        let candidates = try Self.candidates(for: input)
        if feeds.contains(where: { f in
            candidates.contains { f.url.absoluteString.caseInsensitiveCompare($0.absoluteString) == .orderedSame }
        }) {
            throw RSSError.duplicate
        }
        // An explicit scheme is used as typed. With none, try https first, then http.
        var lastError: Error = RSSError.notAFeed
        var resolved: (url: URL, parsed: RSSParsedFeed)?
        for candidate in candidates {
            do {
                resolved = (candidate, try await Self.fetch(candidate))
                break
            } catch {
                lastError = error
            }
        }
        guard let (url, parsed) = resolved else { throw lastError }
        let feed = RSSFeed(url: url, title: parsed.title.isEmpty ? (url.host ?? url.absoluteString) : parsed.title)
        feeds.append(feed)
        saveFeeds()

        // Everything currently in the feed counts as seen; only the newest few
        // land in the Inbox so adding a feed doesn't flood it.
        for a in parsed.articles { markSeen(key(feed, a)) }
        saveSeen()
        let items = parsed.articles.prefix(seedCount).map { makeItem($0, feed: feed) }
        InboxStore.shared.addRSSItems(Array(items))
    }

    // MARK: Drive sync support

    /// Feed list as JSON (used by Drive Sync).
    func exportFeedsData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(feeds)
    }

    /// Merges a feed list from Drive into the local one. Feeds match by URL
    /// (case-insensitive); local entries are kept. Each new feed is fetched once so its
    /// existing articles count as seen and only the newest few reach the Inbox.
    /// Returns the number of feeds added.
    @discardableResult
    func mergeFeeds(from data: Data) async throws -> Int {
        let remote = try JSONDecoder().decode([RSSFeed].self, from: data)
        var added = 0
        for r in remote {
            guard let url = try? Self.normalize(r.url.absoluteString) else { continue }
            if feeds.contains(where: { $0.url.absoluteString.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) {
                continue
            }
            let parsed = try? await Self.fetch(url)
            let title = !r.title.isEmpty ? r.title
                : (parsed?.title.isEmpty == false ? parsed!.title : (url.host ?? url.absoluteString))
            let feed = RSSFeed(url: url, title: title)
            feeds.append(feed)
            added += 1
            if let parsed {
                for a in parsed.articles { markSeen(key(feed, a)) }
                let items = parsed.articles.prefix(seedCount).map { makeItem($0, feed: feed) }
                InboxStore.shared.addRSSItems(Array(items))
            }
        }
        if added > 0 {
            saveFeeds()
            saveSeen()
        }
        return added
    }

    func removeFeed(_ feed: RSSFeed) {
        feeds.removeAll { $0.id == feed.id }
        saveFeeds()
        // Deleting the source also clears its articles from the Inbox,
        // otherwise they linger and the delete looks like it did nothing.
        InboxStore.shared.removeRSSItems(feedID: feed.id, feedTitle: feed.title)
        // And the FeedFry copy, if this feed came from "Generate from Website".
        FeedStore.shared.savedFeeds.removeAll {
            $0.sourceURL.caseInsensitiveCompare(feed.url.absoluteString) == .orderedSame
        }
    }

    // MARK: Refresh

    /// Call on launch / foreground. Skips if refreshed within `minInterval`.
    func refreshIfDue(minInterval: TimeInterval = 30 * 60) async {
        if let last = lastRefresh, Date().timeIntervalSince(last) < minInterval { return }
        await refreshAll()
    }

    /// Fetches every feed in parallel and adds unseen articles to the Inbox.
    /// Returns the number of new items.
    @discardableResult
    func refreshAll() async -> Int {
        guard !isRefreshing, !feeds.isEmpty else { return 0 }
        isRefreshing = true
        defer { isRefreshing = false }

        let snapshot = feeds
        let results: [(RSSFeed, RSSParsedFeed?)] = await withTaskGroup(of: (RSSFeed, RSSParsedFeed?).self) { group in
            for feed in snapshot {
                group.addTask { (feed, try? await Self.fetch(feed.url)) }
            }
            var out: [(RSSFeed, RSSParsedFeed?)] = []
            for await r in group { out.append(r) }
            return out
        }

        var batch: [InboxItem] = []
        var failures = 0
        for (feed, parsed) in results {
            guard let parsed else { failures += 1; continue }
            if let i = feeds.firstIndex(where: { $0.id == feed.id }),
               feeds[i].title.isEmpty, !parsed.title.isEmpty {
                feeds[i].title = parsed.title
            }
            let fresh = parsed.articles.filter { !seenSet.contains(key(feed, $0)) }
            for a in fresh { markSeen(key(feed, a)) }
            batch += fresh.prefix(perRefreshCap).map { makeItem($0, feed: feed) }
        }

        saveSeen()
        saveFeeds()
        InboxStore.shared.addRSSItems(batch)

        let now = Date()
        lastRefresh = now
        UserDefaults.standard.set(now, forKey: lastKey)
        lastError = failures == 0 ? nil : "\(failures) feed\(failures == 1 ? "" : "s") failed to load"
        return batch.count
    }

    // MARK: Helpers

    private func key(_ feed: RSSFeed, _ article: RSSArticle) -> String {
        "\(feed.id.uuidString)|\(article.id)"
    }

    private func markSeen(_ k: String) {
        if seenSet.insert(k).inserted { seenList.append(k) }
    }

    private func saveSeen() {
        if seenList.count > maxSeen {
            seenList.removeFirst(seenList.count - maxSeen)
            seenSet = Set(seenList)
        }
        UserDefaults.standard.set(seenList, forKey: seenKey)
    }

    private func saveFeeds() {
        if let data = try? JSONEncoder().encode(feeds) {
            UserDefaults.standard.set(data, forKey: feedsKey)
        }
    }

    private func makeItem(_ a: RSSArticle, feed: RSSFeed) -> InboxItem {
        let subtitle = a.summary.isEmpty ? feed.title : "\(feed.title) · \(a.summary)"
        let item = InboxItem(
            kind: .rss,
            title: a.title,
            subtitle: subtitle,
            date: min(a.date ?? Date(), Date()),
            link: a.link.isEmpty ? nil : a.link,
            feedID: feed.id
        )
        // Cache the article body for the in-app Feed View (RSSFeedReaderView).
        RSSArticleStore.save(
            RSSArticleContent(
                title: a.title, feedTitle: feed.title, author: a.author,
                link: a.link, date: a.date, html: a.html, imageURL: a.imageURL
            ),
            id: item.id
        )
        return item
    }

    /// URLs to try for what the user typed. A scheme they typed is kept as-is
    /// (no forced https). Without one (or with feed://), https is tried first
    /// and then http.
    nonisolated static func candidates(for input: String) throws -> [URL] {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("feed://") { s = String(s.dropFirst(7)) }

        let raw: [String] = s.contains("://") ? [s] : ["https://" + s, "http://" + s]
        let urls: [URL] = raw.compactMap { str in
            guard let url = URL(string: str),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil else { return nil }
            return url
        }
        guard !urls.isEmpty else { throw RSSError.invalidURL }
        return urls
    }

    /// First candidate (used where only a single URL is needed, e.g. Drive merge).
    nonisolated static func normalize(_ input: String) throws -> URL {
        try candidates(for: input)[0]
    }

    nonisolated static func fetch(_ url: URL) async throws -> RSSParsedFeed {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) RSSReader/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/rss+xml, application/atom+xml, application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RSSError.http(http.statusCode)
        }
        guard let parsed = FeedXMLParser().parse(data),
              !parsed.title.isEmpty || !parsed.articles.isEmpty else { throw RSSError.notAFeed }
        return parsed
    }
}

// MARK: - Parser (RSS 2.0 + Atom)

private final class FeedXMLParser: NSObject, XMLParserDelegate {
    private struct Draft {
        var title = "", link = "", guid = "", summary = "", date = ""
        var contentHTML = "", descHTML = "", author = "", image = ""
    }

    private var result = RSSParsedFeed()
    private var draft = Draft()
    private var inItem = false
    private var imageDepth = 0
    private var inAuthor = false
    private var text = ""

    func parse(_ data: Data) -> RSSParsedFeed? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        let ok = parser.parse()
        return (ok || !result.articles.isEmpty) ? result : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "item", "entry":
            inItem = true
            draft = Draft()
        case "image":
            imageDepth += 1
        case "author":
            if inItem { inAuthor = true }
        case "media:content", "media:thumbnail":
            // Feed-supplied cover (skip non-image media like video/audio).
            if inItem, draft.image.isEmpty, let u = attributeDict["url"], !u.isEmpty {
                let type = attributeDict["type"] ?? ""
                let medium = attributeDict["medium"] ?? ""
                if elementName == "media:thumbnail" || type.hasPrefix("image") || medium == "image" || (type.isEmpty && medium.isEmpty) {
                    draft.image = u
                }
            }
        case "enclosure":
            if inItem, draft.image.isEmpty, let u = attributeDict["url"], (attributeDict["type"] ?? "").hasPrefix("image") {
                draft.image = u
            }
        case "link":
            // Atom: <link rel="alternate" href="..."/>
            if inItem, let href = attributeDict["href"], !href.isEmpty {
                let rel = attributeDict["rel"] ?? "alternate"
                if rel == "alternate", draft.link.isEmpty { draft.link = href }
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch elementName {
            case "title": if draft.title.isEmpty { draft.title = t }
            case "link": if draft.link.isEmpty, !t.isEmpty { draft.link = t }
            case "guid", "id": if draft.guid.isEmpty { draft.guid = t }
            case "description", "summary", "content:encoded", "content":
                if draft.summary.isEmpty { draft.summary = t }
                let isFull = elementName == "content:encoded" || elementName == "content"
                if isFull { if draft.contentHTML.isEmpty { draft.contentHTML = t } }
                else if draft.descHTML.isEmpty { draft.descHTML = t }
            case "dc:creator":
                if draft.author.isEmpty { draft.author = Self.clean(t) }
            case "name":
                if inAuthor, draft.author.isEmpty { draft.author = Self.clean(t) }
            case "author":
                inAuthor = false
                if draft.author.isEmpty, !t.isEmpty { draft.author = Self.clean(t) }
            case "pubDate", "published", "updated", "dc:date":
                if draft.date.isEmpty { draft.date = t }
            case "item", "entry":
                finishItem()
                inItem = false
            default: break
            }
        } else if elementName == "title", imageDepth == 0, result.title.isEmpty {
            result.title = Self.clean(t)
        }
        if elementName == "image", imageDepth > 0 { imageDepth -= 1 }
        text = ""
    }

    private func finishItem() {
        var link = draft.link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {} else { link = "" }

        let summaryFull = Self.clean(draft.summary)
        var title = Self.clean(draft.title)
        guard !title.isEmpty || !summaryFull.isEmpty || !link.isEmpty else { return }
        if title.isEmpty {
            title = summaryFull.isEmpty ? (URL(string: link)?.host ?? "Untitled") : String(summaryFull.prefix(80))
        }

        let id = [draft.guid, link, title + draft.date].first { !$0.isEmpty } ?? UUID().uuidString
        let html = draft.contentHTML.isEmpty ? draft.descHTML : draft.contentHTML

        // Cover: explicit media tag first, else the first <img> in the body.
        var image = draft.image
        if image.isEmpty,
           let r = html.range(of: "<img[^>]+src=[\"']([^\"']+)[\"']", options: .regularExpression) {
            let tag = String(html[r])
            if let s = tag.range(of: "src=[\"']([^\"']+)", options: .regularExpression) {
                image = String(tag[s]).replacingOccurrences(of: "src=", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        if !image.lowercased().hasPrefix("http") { image = "" }

        result.articles.append(RSSArticle(
            id: id,
            title: title,
            link: link,
            summary: String(summaryFull.prefix(200)),
            date: Self.parseDate(draft.date),
            html: html,
            author: draft.author,
            imageURL: image.isEmpty ? nil : image
        ))
    }

    // MARK: Text + date helpers

    static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let named: [(String, String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " "),
        ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&rdquo;", "”"),
        ("&ldquo;", "“"), ("&ndash;", "–"), ("&mdash;", "—"), ("&amp;", "&")
    ]

    private static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = input
        if let regex = try? NSRegularExpression(pattern: "&#([xX]?[0-9A-Fa-f]+);") {
            let ns = input as NSString
            for m in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)).reversed() {
                let code = ns.substring(with: m.range(at: 1))
                let value = code.lowercased().hasPrefix("x")
                    ? UInt32(code.dropFirst(), radix: 16)
                    : UInt32(code)
                if let v = value, let scalar = Unicode.Scalar(v) {
                    out = (out as NSString).replacingCharacters(in: m.range, with: String(Character(scalar)))
                }
            }
        }
        for (entity, char) in named { out = out.replacingOccurrences(of: entity, with: char) }
        return out
    }

    private static let formatters: [DateFormatter] = [
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss"
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private static let isoPlain = ISO8601DateFormatter()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parseDate(_ s: String) -> Date? {
        guard !s.isEmpty else { return nil }
        if let d = isoPlain.date(from: s) ?? isoFractional.date(from: s) { return d }
        for f in formatters { if let d = f.date(from: s) { return d } }
        return nil
    }
}

// MARK: - In-app Safari

struct RSSSafariItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct RSSSafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

// MARK: - Feeds sheet

struct RSSFeedsSheet: View {
    @ObservedObject private var engine = RSSFeedEngine.shared
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorText: String?
    @State private var resultText: String?
    @State private var showFeedFry = false
    @State private var feedToDelete: RSSFeed?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("RSS Feeds")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.accent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            addRow.padding(.horizontal, 16)

            feedFryButton
                .padding(.horizontal, 16)
                .padding(.top, 10)

            if let errorText {
                Text(errorText)
                    .font(.system(size: 12))
                    .foregroundColor(.red.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }

            if engine.feeds.isEmpty { emptyState } else { feedList }

            footer
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showFeedFry) {
            AddFeedView { feed in addFromFeedFry(feed) }
        }
        .alert(
            "Delete Feed?",
            isPresented: Binding(get: { feedToDelete != nil }, set: { if !$0 { feedToDelete = nil } }),
            presenting: feedToDelete
        ) { feed in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                withAnimation { engine.removeFeed(feed) }
            }
        } message: { feed in
            Text("Removes \(feed.title) and its articles from the Inbox.")
        }
    }

    private var feedFryButton: some View {
        Button {
            showFeedFry = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Generate from Website")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                    Text("No feed URL? FeedFry builds one from any page.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.gray.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    /// FeedFry produced a feed URL (native, autodiscovered, or feedfry.com/rss/…);
    /// subscribe the Inbox engine to it so articles flow into the Inbox.
    private func addFromFeedFry(_ feed: FeedFryFeed) {
        errorText = nil
        resultText = nil
        Task {
            do {
                try await engine.addFeed(feed.sourceURL)
                resultText = "Added \(feed.title)"
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            TextField("", text: $urlText, prompt: Text("Paste feed URL").foregroundColor(.gray))
                .font(.system(size: 15))
                .foregroundColor(.white)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(add)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
                )

            Button(action: add) {
                Group {
                    if isAdding {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "plus").font(.system(size: 15, weight: .bold))
                    }
                }
                .foregroundColor(.black)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white))
            }
            .disabled(isAdding || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(urlText.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
        }
    }

    private var feedList: some View {
        List {
            ForEach(engine.feeds) { feed in
                VStack(alignment: .leading, spacing: 2) {
                    Text(feed.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(feed.url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                .padding(.vertical, 2)
                .listRowBackground(Color.white.opacity(0.05))
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        feedToDelete = feed
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        feedToDelete = feed
                    } label: {
                        Label("Delete Feed", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.gray.opacity(0.6))
            Text("No feeds yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            Text("Add an RSS or Atom URL. New articles show up in your Inbox.")
                .font(.system(size: 13))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Button {
                Task {
                    resultText = nil
                    let n = await engine.refreshAll()
                    resultText = n == 0 ? "No new articles" : "\(n) new article\(n == 1 ? "" : "s")"
                }
            } label: {
                HStack(spacing: 8) {
                    if engine.isRefreshing { ProgressView().tint(.black) }
                    Text("Refresh Now").font(.system(size: 15, weight: .semibold))
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
            }
            .disabled(engine.isRefreshing || engine.feeds.isEmpty)
            .opacity(engine.feeds.isEmpty ? 0.5 : 1)

            Text(statusLine)
                .font(.system(size: 11))
                .foregroundColor(engine.lastError == nil ? .gray : .red.opacity(0.9))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var statusLine: String {
        if let e = engine.lastError { return e }
        if let r = resultText { return r }
        if let last = engine.lastRefresh {
            return "Last refreshed " + last.formatted(date: .abbreviated, time: .shortened)
        }
        return "Never refreshed"
    }

    private func add() {
        let input = urlText
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !isAdding else { return }
        isAdding = true
        errorText = nil
        Task {
            do {
                try await engine.addFeed(input)
                urlText = ""
            } catch {
                errorText = error.localizedDescription
            }
            isAdding = false
        }
    }
}
