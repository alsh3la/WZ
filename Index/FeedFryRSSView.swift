//
//  RS Infinity
//
//  Created by RS on 26/04/2026.
//


//
//  FeedFryRSSView.swift
//
//

import SwiftUI
import Combine

// MARK: - Models

struct RSSItem: Identifiable, Codable, Hashable, Equatable {
    let id: UUID
    var title: String
    var link: String?
    var description: String?
    var pubDate: String?
    var imageURL: String?

    init(id: UUID = UUID(), title: String, link: String? = nil, description: String? = nil, pubDate: String? = nil, imageURL: String? = nil) {
        self.id = id
        self.title = title
        self.link = link
        self.description = description
        self.pubDate = pubDate
        self.imageURL = imageURL
    }
}

struct FeedFryFeed: Identifiable, Codable, Hashable, Equatable {
    var id: UUID
    let title: String
    let description: String?
    let link: String?
    let imageURL: String?
    var items: [RSSItem]
    let sourceURL: String
    var addedAt: Date

    init(id: UUID = UUID(), title: String, description: String? = nil, link: String? = nil, imageURL: String? = nil, items: [RSSItem] = [], sourceURL: String, addedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.description = description
        self.link = link
        self.imageURL = imageURL
        self.items = items
        self.sourceURL = sourceURL
        self.addedAt = addedAt
    }
}

// MARK: - RSS XML Parser

class FeedFryParser: NSObject, XMLParserDelegate {
    private var currentElement = ""
    private var currentText = ""
    private var currentItem: RSSItem?
    private var feedTitle = ""
    private var feedDescription = ""
    private var feedLink = ""
    private var feedImageURL = ""
    private var isInItem = false
    private var isInImage = false
    private var parsedItems: [RSSItem] = []
    private var currentLinkHref: String? = nil
    var parsedFeed: (title: String, description: String?, link: String?, imageURL: String?, items: [RSSItem])?

    func parse(data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.delegate = self
        return parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""

        if elementName == "item" || elementName == "entry" {
            isInItem = true
            currentItem = RSSItem(title: "")
        }

        if elementName == "image" && !isInItem {
            isInImage = true
        }
        // Atom feeds use <link href="..." rel="alternate"/> — capture href at open tag
                // because self-closing elements produce no foundCharacters
                if elementName == "link", let href = attributeDict["href"], !href.isEmpty {
                    let rel = attributeDict["rel"] ?? "alternate"
                    // Only take alternate/self links, not hub/self/related
                    if rel == "alternate" || rel == "self" || attributeDict["rel"] == nil {
                        currentLinkHref = href
                    }
                } else {
                    currentLinkHref = nil
                }
        // Handle media:content or enclosure for images
        if isInItem, (elementName == "media:content" || elementName == "enclosure" || elementName == "media:thumbnail") {
            if let url = attributeDict["url"] ?? attributeDict["href"] {
                currentItem?.imageURL = url
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if isInItem {
            switch elementName {
            case "title":
                currentItem?.title = trimmed.isEmpty ? "Untitled" : trimmed
            case "link":
                            // Prefer href attribute (Atom), fall back to text content (RSS)
                            let resolved = currentLinkHref ?? (trimmed.isEmpty ? nil : trimmed)
                            if currentItem?.link == nil, let link = resolved {
                                currentItem?.link = link
                            }
            case "description", "summary", "content:encoded":
                if currentItem?.description == nil || trimmed.count > (currentItem?.description?.count ?? 0) {
                    currentItem?.description = trimmed
                }
            case "pubDate", "published", "updated", "dc:date":
                currentItem?.pubDate = trimmed
            case "media:content", "media:thumbnail":
                if currentItem?.imageURL == nil, let url = currentText.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                    currentItem?.imageURL = url
                }
            case "item", "entry":
                if let item = currentItem, !item.title.isEmpty {
                    parsedItems.append(item)
                }
                currentItem = nil
                isInItem = false
            default:
                break
            }
        } else if isInImage {
            switch elementName {
            case "title":
                if feedTitle.isEmpty { feedTitle = trimmed }
            case "url":
                feedImageURL = trimmed
            case "link":
                if feedLink.isEmpty { feedLink = trimmed }
            case "image":
                isInImage = false
            default:
                break
            }
        } else {
            switch elementName {
            case "title":
                feedTitle = trimmed
            case "description", "subtitle":
                feedDescription = trimmed
            case "link":
                            if feedLink.isEmpty {
                                feedLink = currentLinkHref ?? trimmed
                            }
            default:
                break
            }
        }

        currentLinkHref = nil   // ← reset after each close tag
                currentText = ""
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        parsedFeed = (
            title: feedTitle.isEmpty ? "Untitled Feed" : feedTitle,
            description: feedDescription.isEmpty ? nil : feedDescription,
            link: feedLink.isEmpty ? nil : feedLink,
            imageURL: feedImageURL.isEmpty ? nil : feedImageURL,
            items: parsedItems
        )
    }
}

// MARK: - Network Service

enum FeedFryError: LocalizedError {
    case invalidURL
    case networkError(Error)
    case parsingFailed
    case emptyFeed
    case notFound

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "The URL you entered is not valid."
        case .networkError(let error): return "Network error: \(error.localizedDescription)"
        case .parsingFailed: return "Could not parse the RSS feed. The site may not be supported."
        case .emptyFeed: return "The generated feed has no items."
        case .notFound: return "FeedFry could not generate a feed for this URL."
        }
    }
}

// MARK: - Network Service

class FeedFryService: ObservableObject {
    static let shared = FeedFryService()

    func generateFeed(from urlString: String, incognito: Bool = false) async throws -> FeedFryFeed {
        guard let inputURL = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = inputURL.scheme, ["http", "https"].contains(scheme.lowercased()) else {
            throw FeedFryError.invalidURL
        }

        // 1. Try the URL directly as RSS/Atom
        if let feed = try? await fetchAndParse(url: inputURL, incognito: incognito) {
            return feed
        }

        // 2. Fetch as HTML and look for autodiscovery <link> tags
        if let discoveredURL = try? await discoverFeedURL(from: inputURL, incognito: incognito),
           let feed = try? await fetchAndParse(url: discoveredURL, incognito: incognito) {
            return feed
        }

        // 3. Probe common feed suffixes
        let suffixes = ["/feed", "/rss", "/feed.xml", "/rss.xml", "/atom.xml",
                        "/index.xml", "/feed/rss", "/rss/index.rss"]
        let base = inputURL.scheme! + "://" + inputURL.host!
        for suffix in suffixes {
            if let probeURL = URL(string: base + suffix),
               let feed = try? await fetchAndParse(url: probeURL, incognito: incognito) {
                return feed
            }
        }

        throw FeedFryError.notFound
    }

    // MARK: - Helpers

    private func fetchAndParse(url: URL, allowEmpty: Bool = false, incognito: Bool = false) async throws -> FeedFryFeed {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/rss+xml,application/atom+xml,application/xml,text/xml,*/*", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        // Incognito: never let a previously-cached (possibly bad) response get served
        // back on a later attempt/app relaunch — always hit the network fresh.
        if incognito {
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        }

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw FeedFryError.networkError(NSError(domain: "FeedFry", code: -1))
        }

        let parser = FeedFryParser()
        // allowEmpty=true lets zero-item feeds through (FeedFry path shows "No articles found")
        guard parser.parse(data: data), let result = parser.parsedFeed,
              (!result.items.isEmpty || allowEmpty) else {
            throw FeedFryError.parsingFailed
        }

        return FeedFryFeed(
            title: result.title,
            description: result.description,
            link: result.link,
            imageURL: result.imageURL,
            items: result.items,
            sourceURL: url.absoluteString
        )
    }

    /// Fetches an RSS feed from a feedfry.com/rss/{hash} URL.
    /// Called after FeedFryWebFlowViewController hands back the generated RSS URL.
    func fetchFeedFryRSS(from rssURL: String, incognito: Bool = false) async throws -> FeedFryFeed {
        guard let url = URL(string: rssURL) else { throw FeedFryError.invalidURL }
        // Allow empty items — detail view will show "No articles found" if needed
        return try await fetchAndParse(url: url, allowEmpty: true, incognito: incognito)
    }

    /// Fetches the page as HTML and extracts the first RSS/Atom autodiscovery link.
    private func discoverFeedURL(from url: URL, incognito: Bool = false) async throws -> URL? {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        if incognito {
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        }

        let (data, _) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        // Match <link ... type="application/rss+xml" ... href="..."> in any attribute order
        let pattern = #"<link[^>]+type="application/(rss|atom)\+xml"[^>]+href="([^"]+)""#
        let pattern2 = #"<link[^>]+href="([^"]+)"[^>]+type="application/(rss|atom)\+xml""#

        func extractHref(_ regex: String) -> URL? {
            guard let range = html.range(of: regex, options: .regularExpression) else { return nil }
            let match = String(html[range])
            guard let hrefRange = match.range(of: #"href="([^"]+)""#, options: .regularExpression) else { return nil }
            let hrefAttr = String(match[hrefRange])
            let raw = hrefAttr.replacingOccurrences(of: "href=\"", with: "").replacingOccurrences(of: "\"", with: "")
            if raw.hasPrefix("http") { return URL(string: raw) }
            // relative URL → resolve against base
            return URL(string: raw, relativeTo: url)?.absoluteURL
        }

        return extractHref(pattern) ?? extractHref(pattern2)
    }
}

// MARK: - Persistence

class FeedStore: ObservableObject {
    static let shared = FeedStore()
    private let feedsKey = "com.feedfry.savedFeeds"

    @Published var savedFeeds: [FeedFryFeed] = [] {
        didSet { persist() }
    }

    init() {
        load()
    }

    func add(_ feed: FeedFryFeed) {
        // Avoid duplicates by source URL
        if savedFeeds.contains(where: { $0.sourceURL == feed.sourceURL }) {
            if let index = savedFeeds.firstIndex(where: { $0.sourceURL == feed.sourceURL }) {
                savedFeeds[index] = feed
            }
        } else {
            savedFeeds.insert(feed, at: 0)
        }
    }

    func remove(_ feed: FeedFryFeed) {
        savedFeeds.removeAll { $0.id == feed.id }
    }

    func refresh(feed: FeedFryFeed) async throws -> FeedFryFeed {
        var updated = try await FeedFryService.shared.generateFeed(from: feed.sourceURL)
        updated.id = feed.id // Keep same ID
        updated.addedAt = feed.addedAt
        if let index = savedFeeds.firstIndex(where: { $0.id == feed.id }) {
            savedFeeds[index] = updated
        }
        return updated
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(savedFeeds) {
            UserDefaults.standard.set(data, forKey: feedsKey)
        }
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: feedsKey),
           let feeds = try? JSONDecoder().decode([FeedFryFeed].self, from: data) {
            savedFeeds = feeds
        }
    }
}

// MARK: - Design Tokens

private enum FeedFryDesign {
    static let accent = Color(red: 0.95, green: 0.50, blue: 0.20)    // Warm orange
    static let accentSoft = Color(red: 0.95, green: 0.50, blue: 0.20, opacity: 0.16)
    static let bg = Color(white: 0.08)                                // Matches the Inbox feeds sheet
    static let card = Color(white: 0.13)
    static let textPrimary = Color.white
    static let textSecondary = Color(white: 0.66)
    static let textTertiary = Color(white: 0.45)
    static let separator = Color(white: 0.22)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.33)
    static let success = Color(red: 0.30, green: 0.80, blue: 0.50)
}

// MARK: - Main Container View

struct FeedFryRSSView: View {
    @StateObject private var store = FeedStore.shared
    @State private var showAddSheet = false
    @State private var selectedFeed: FeedFryFeed?

    var body: some View {
        NavigationStack {
            ZStack {
                FeedFryDesign.bg.ignoresSafeArea()

                if store.savedFeeds.isEmpty {
                    emptyState
                } else {
                    feedList
                }

                // iOS 16-compatible programmatic navigation
                NavigationLink(
                    destination: Group {
                        if let feed = selectedFeed { FeedDetailView(feed: feed) }
                    },
                    isActive: Binding(
                        get: { selectedFeed != nil },
                        set: { if !$0 { selectedFeed = nil } }
                    )
                ) { EmptyView() }
            }
            .preferredColorScheme(.dark)
            .navigationTitle("FeedFry")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title2)
                            .foregroundStyle(FeedFryDesign.accent)
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddFeedView()
            }

        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(FeedFryDesign.accent.opacity(0.6))
                .padding(.bottom, 8)

            Text("No feeds yet")
                .font(.title2.bold())
                .foregroundStyle(FeedFryDesign.textPrimary)

            Text("Add any website URL and FeedFry\ngenerates an RSS feed for it.")
                .font(.subheadline)
                .foregroundStyle(FeedFryDesign.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)

            Button {
                showAddSheet = true
            } label: {
                Label("Add Your First Feed", systemImage: "plus")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                    .background(FeedFryDesign.accent, in: Capsule())
                    .shadow(color: FeedFryDesign.accent.opacity(0.3), radius: 8, y: 4)
            }
            .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 40)
    }

    private var feedList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(store.savedFeeds) { feed in
                    FeedCardView(feed: feed) {
                        selectedFeed = feed
                    } onDelete: {
                        withAnimation(.easeOut(duration: 0.25)) {
                            store.remove(feed)
                        }
                    }
                }
            }
            .padding()
        }
    }
}

// MARK: - Feed Card

struct FeedCardView: View {
    let feed: FeedFryFeed
    let onTap: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                // Feed icon / image
                FeedIconView(imageURL: feed.imageURL, title: feed.title)
                    .frame(width: 50, height: 50)

                VStack(alignment: .leading, spacing: 4) {
                    Text(feed.title)
                        .font(.headline)
                        .foregroundStyle(FeedFryDesign.textPrimary)
                        .lineLimit(1)

                    if let desc = feed.description, !desc.isEmpty {
                        Text(desc.strippedHTML)
                            .font(.caption)
                            .foregroundStyle(FeedFryDesign.textSecondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 12) {
                        Label("\(feed.items.count)", systemImage: "doc.text")
                        Text(URL(string: feed.sourceURL)?.host ?? feed.sourceURL)
                            .lineLimit(1)
                    }
                    .font(.caption2)
                    .foregroundStyle(FeedFryDesign.textTertiary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(FeedFryDesign.textTertiary)
            }
            .padding(14)
            .background(FeedFryDesign.card)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(FeedFryDesign.separator, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                Label("Delete Feed", systemImage: "trash")
            }
        }
    }
}

// MARK: - Feed Icon

struct FeedIconView: View {
    let imageURL: String?
    let title: String

    var body: some View {
        Group {
            if let imageURL, let url = URL(string: imageURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        fallbackIcon
                    }
                }
            } else {
                fallbackIcon
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(FeedFryDesign.separator, lineWidth: 0.5)
        )
    }

    private var fallbackIcon: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [FeedFryDesign.accent.opacity(0.15), FeedFryDesign.accent.opacity(0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                Text(String(title.prefix(1)).uppercased())
                    .font(.title2.bold())
                    .foregroundStyle(FeedFryDesign.accent)
            )
    }
}

// MARK: - Add Feed Sheet

struct AddFeedView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var service = FeedFryService.shared
    @StateObject private var store = FeedStore.shared

    @State private var urlText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var showSuccess = false
    @State private var showFeedFryBrowser = false
    @AppStorage("com.feedfry.incognitoMode") private var incognitoMode = false
    /// Rewrites the site URL to http:// before generating (https:// → http://,
    /// no scheme → http://). Needs an ATS exception in Info.plist for plain http.
    @AppStorage("com.feedfry.forceHTTP") private var forceHTTP = false

    /// Called after a feed is generated and saved, so a host (e.g. the Inbox
    /// "RSS Feeds" sheet) can subscribe to `feed.sourceURL`.
    var onFeedAdded: ((FeedFryFeed) -> Void)?

    init(onFeedAdded: ((FeedFryFeed) -> Void)? = nil) {
        self.onFeedAdded = onFeedAdded
    }

    /// What actually gets sent to FeedFry / probed. A missing scheme is
    /// filled in with https://; with "Force http://" on, the scheme is
    /// rewritten to http:// instead.
    private var effectiveURLText: String {
        var t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }
        if forceHTTP {
            if t.lowercased().hasPrefix("https://") {
                t = "http://" + t.dropFirst(8)
            } else if !t.contains("://") {
                t = "http://" + t
            }
        } else if !t.contains("://") {
            t = "https://" + t
        }
        return t
    }

    private var isValidURL: Bool {
        guard let url = URL(string: effectiveURLText),
              let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()),
              url.host != nil else {
            return false
        }
        return true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Header illustration
                    VStack(spacing: 12) {
                        Image(systemName: "dot.radiowaves.forward")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(FeedFryDesign.accent)

                        Text("Generate RSS from any website")
                            .font(.headline)
                            .foregroundStyle(FeedFryDesign.textPrimary)

                        Text("Paste a URL and FeedFry will create an RSS feed you can subscribe to.")
                            .font(.subheadline)
                            .foregroundStyle(FeedFryDesign.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                    }
                    .padding(.top, 8)

                    // URL Input
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Website URL")
                            .font(.caption.bold())
                            .foregroundStyle(FeedFryDesign.textSecondary)
                            .textCase(.uppercase)

                        HStack {
                            Image(systemName: "link")
                                .foregroundStyle(FeedFryDesign.textTertiary)
                                .font(.subheadline)

                            TextField("https://example.com", text: $urlText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.body)

                            if !urlText.isEmpty {
                                Button {
                                    urlText = ""
                                    errorMessage = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(FeedFryDesign.textTertiary)
                                }
                            }
                        }
                        .padding(12)
                        .background(FeedFryDesign.card)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(errorMessage != nil ? FeedFryDesign.danger : FeedFryDesign.separator, lineWidth: 1)
                        )
                    }

                    // Error message
                    if let error = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(FeedFryDesign.danger)
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(FeedFryDesign.danger)
                            Spacer()
                        }
                        .padding(12)
                        .background(FeedFryDesign.danger.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // Incognito toggle
                    Toggle(isOn: $incognitoMode) {
                        HStack(spacing: 10) {
                            Image(systemName: incognitoMode ? "eyeglasses" : "eyeglasses")
                                .foregroundStyle(incognitoMode ? FeedFryDesign.accent : FeedFryDesign.textTertiary)
                                .font(.subheadline)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Incognito Mode")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(FeedFryDesign.textPrimary)
                                Text("No cache, cookies, or bad results carry over next time")
                                    .font(.caption)
                                    .foregroundStyle(FeedFryDesign.textSecondary)
                            }
                        }
                    }
                    .tint(FeedFryDesign.accent)
                    .padding(12)
                    .background(FeedFryDesign.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(FeedFryDesign.separator, lineWidth: 1)
                    )

                    // Force http toggle
                    Toggle(isOn: $forceHTTP) {
                        HStack(spacing: 10) {
                            Image(systemName: "lock.open")
                                .foregroundStyle(forceHTTP ? FeedFryDesign.accent : FeedFryDesign.textTertiary)
                                .font(.subheadline)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Force http://")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(FeedFryDesign.textPrimary)
                                Text("Use http:// for the site URL instead of https://")
                                    .font(.caption)
                                    .foregroundStyle(FeedFryDesign.textSecondary)
                            }
                        }
                    }
                    .tint(FeedFryDesign.accent)
                    .padding(12)
                    .background(FeedFryDesign.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(FeedFryDesign.separator, lineWidth: 1)
                    )

                    // Example URLs
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Try these")
                            .font(.caption.bold())
                            .foregroundStyle(FeedFryDesign.textTertiary)
                            .textCase(.uppercase)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                exampleChip("https://news.ycombinator.com")
                                exampleChip("https://www.reddit.com/r/apple")
                                exampleChip("https://medium.com")
                            }
                        }
                    }

                    // Generate button
                    Button {
                        generateFeed()
                    } label: {
                        Group {
                            if isLoading {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.85)
                                    Text("Generating...")
                                }
                            } else {
                                Label("Generate RSS Feed", systemImage: "antenna.radiowaves.left.and.right")
                            }
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            Group {
                                if isValidURL && !isLoading {
                                    FeedFryDesign.accent
                                } else {
                                    FeedFryDesign.textTertiary.opacity(0.5)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        )
                    }
                    .disabled(!isValidURL || isLoading)
                    .animation(.easeOut(duration: 0.2), value: isValidURL)

                    // Powered by
                    Text("Powered by feedfry.com")
                        .font(.caption2)
                        .foregroundStyle(FeedFryDesign.textTertiary)
                }
                .padding()
            }
            .background(FeedFryDesign.bg.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .navigationTitle("Add Feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(FeedFryDesign.textSecondary)
                }
            }
            .overlay {
                if showSuccess {
                    successOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.25), value: errorMessage)
            .fullScreenCover(isPresented: $showFeedFryBrowser) {
                FeedFryWebFlowSheet(targetURL: effectiveURLText, incognito: incognitoMode) { rssURL in
                    showFeedFryBrowser = false
                    isLoading = true
                    Task {
                        do {
                            let feed = try await service.fetchFeedFryRSS(from: rssURL, incognito: incognitoMode)
                            await MainActor.run {
                                store.add(feed); onFeedAdded?(feed)
                                isLoading = false
                                withAnimation(.easeOut(duration: 0.3)) { showSuccess = true }
                            }
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            await MainActor.run { dismiss() }
                        } catch {
                            await MainActor.run {
                                isLoading = false
                                errorMessage = "Could not fetch the generated feed."
                            }
                        }
                    }
                } onCancel: {
                    showFeedFryBrowser = false
                    isLoading = false
                }
            }
        }
    }

    private func exampleChip(_ url: String) -> some View {
        Button {
            urlText = url
            errorMessage = nil
        } label: {
            Text(url.replacingOccurrences(of: "https://", with: ""))
                .font(.caption)
                .foregroundStyle(FeedFryDesign.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(FeedFryDesign.accentSoft)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var successOverlay: some View {
        ZStack {
            Color.black.opacity(0.1).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(FeedFryDesign.success)

                Text("Feed Added!")
                    .font(.title3.bold())
                    .foregroundStyle(FeedFryDesign.textPrimary)

                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 12)
                        .background(FeedFryDesign.accent, in: Capsule())
                }
            }
            .padding(32)
            .background(FeedFryDesign.card)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 8)
            .padding(40)
        }
    }

    private func generateFeed() {
        guard isValidURL else { return }
        urlText = effectiveURLText   // show the auto-inserted scheme in the field
        errorMessage = nil
        isLoading = true

        Task {
            // Step 1: Try direct RSS discovery (native feed, autodiscovery, common suffixes)
            if let feed = try? await service.generateFeed(from: effectiveURLText, incognito: incognitoMode) {
                await MainActor.run {
                    store.add(feed); onFeedAdded?(feed)
                    isLoading = false
                    withAnimation(.easeOut(duration: 0.3)) { showSuccess = true }
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await MainActor.run { dismiss() }
                return
            }
            // Step 2: Direct methods failed → launch the FeedFry web automation.
            // A hidden WKWebView submits the URL to feedfry.com. When the preview
            // page loads the user is shown the version options and taps their choice.
            // We intercept the resulting feedfry.com/rss/{hash} URL and fetch it.
            await MainActor.run {
                isLoading = false
                showFeedFryBrowser = true
            }
        }
    }
}

// MARK: - Feed Detail View

struct FeedDetailView: View {
    let feed: FeedFryFeed
    @StateObject private var store = FeedStore.shared
    @State private var refreshedFeed: FeedFryFeed?
    @State private var isRefreshing = false
    @State private var selectedItem: RSSItem?
    @State private var showError = false
    @State private var errorMessage = ""

    private var displayFeed: FeedFryFeed {
        refreshedFeed ?? feed
    }

    var body: some View {
        ZStack {
            FeedFryDesign.bg.ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 0) {
                    // Feed header
                    feedHeader

                    Divider().padding(.horizontal)

                    // Items
                    if displayFeed.items.isEmpty {
                        emptyItems
                    } else {
                        ForEach(displayFeed.items) { item in
                            FeedItemRow(item: item)
                                .onTapGesture { selectedItem = item }
                                .padding(.horizontal)
                            if item.id != displayFeed.items.last?.id {
                                Divider().padding(.leading, 74)
                            }
                        }
                    }
                }
                .padding(.top)
            }
        }
        .navigationTitle(displayFeed.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refreshFeed()
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
            }

            ToolbarItem(placement: .navigation) {
                Menu {
                    if let link = displayFeed.link, let url = URL(string: link) {
                        Link(destination: url) {
                            Label("Open Website", systemImage: "safari")
                        }
                    }
                    if let rssURL = URL(string: "https://feedfry.com/rss?url=\((displayFeed.sourceURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))") {
                        ShareLink(item: rssURL) {
                            Label("Share RSS URL", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $selectedItem) { item in
            FeedItemWebView(item: item)
        }
        .alert("Refresh Failed", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var feedHeader: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                FeedIconView(imageURL: displayFeed.imageURL, title: displayFeed.title)
                    .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    if let desc = displayFeed.description, !desc.isEmpty {
                        Text(desc.strippedHTML)
                            .font(.subheadline)
                            .foregroundStyle(FeedFryDesign.textSecondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 16) {
                        Label("\(displayFeed.items.count) items", systemImage: "doc.text")
                        Label(URL(string: displayFeed.sourceURL)?.host ?? displayFeed.sourceURL, systemImage: "globe")
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(FeedFryDesign.textTertiary)
                }

                Spacer()
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
    }

    private var emptyItems: some View {
        VStack(spacing: 10) {
            Spacer().frame(height: 40)
            Image(systemName: "tray")
                .font(.title)
                .foregroundStyle(FeedFryDesign.textTertiary)
            Text("No articles found")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FeedFryDesign.textSecondary)
            Text("FeedFry couldn't extract articles from this site.\nTry refreshing or check the source URL.")
                .font(.caption)
                .foregroundStyle(FeedFryDesign.textTertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .padding(.top, 20)
        .padding(.horizontal, 32)
    }

    private func refreshFeed() {
        isRefreshing = true
        Task {
            do {
                let updated = try await store.refresh(feed: feed)
                withAnimation { refreshedFeed = updated }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isRefreshing = false
        }
    }
}

// MARK: - Feed Item Row

struct FeedItemRow: View {
    let item: RSSItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                if let imageURL = item.imageURL, let url = URL(string: imageURL) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            RoundedRectangle(cornerRadius: 6)
                                .fill(FeedFryDesign.separator)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(FeedFryDesign.accentSoft)
                        .frame(width: 56, height: 56)
                        .overlay(
                            Image(systemName: "doc.text")
                                .font(.caption)
                                .foregroundStyle(FeedFryDesign.accent)
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FeedFryDesign.textPrimary)
                        .lineLimit(2)

                    if let desc = item.description, !desc.strippedHTML.isEmpty {
                        Text(desc.strippedHTML)
                            .font(.caption)
                            .foregroundStyle(FeedFryDesign.textSecondary)
                            .lineLimit(2)
                    }

                    if let date = item.pubDate {
                        Text(formatDate(date))
                            .font(.caption2)
                            .foregroundStyle(FeedFryDesign.textTertiary)
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func formatDate(_ dateString: String) -> String {
        let formatters: [ISO8601DateFormatter] = {
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime]
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return [f1, f2]
        }()

        for formatter in formatters {
            if let date = formatter.date(from: dateString) {
                return date.formatted(.dateTime.month().day().year())
            }
        }

        // Fallback: RFC 2822
        let rfcFormatter = DateFormatter()
        rfcFormatter.locale = Locale(identifier: "en_US_POSIX")
        rfcFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = rfcFormatter.date(from: dateString) {
            return date.formatted(.dateTime.month().day().year())
        }

        return dateString
    }
}

// MARK: - Web View for Item

import WebKit

struct FeedItemWebView: View {
    let item: RSSItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FeedWebView(htmlContent: buildHTML())
                .preferredColorScheme(.dark)
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if let link = item.link, let url = URL(string: link) {
                            Link(destination: url) {
                                Image(systemName: "safari")
                            }
                        }
                    }
                }
        }
    }

    private func buildHTML() -> String {
        let desc = item.description?.strippedHTML ?? ""
        let date = item.pubDate ?? ""

        return """
        <!DOCTYPE html>
        <html>
        <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="dark">
            <style>
                :root {
                    --bg: #141414;
                    --card: #212121;
                    --text: #EDEDED;
                    --secondary: #A8A8A8;
                    --accent: #F28033;
                    --border: #383838;
                }
                * { box-sizing: border-box; margin: 0; padding: 0; }
                body {
                    font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', system-ui, sans-serif;
                    background: var(--bg);
                    color: var(--text);
                    line-height: 1.65;
                    padding: 16px;
                }
                .meta {
                    font-size: 13px;
                    color: var(--secondary);
                    margin-bottom: 16px;
                    padding-bottom: 12px;
                    border-bottom: 1px solid var(--border);
                }
                .content {
                    background: var(--card);
                    border-radius: 12px;
                    padding: 20px;
                    box-shadow: 0 1px 3px rgba(0,0,0,0.04);
                }
                .content p { margin-bottom: 14px; }
                .content img { max-width: 100%; border-radius: 8px; margin: 12px 0; }
                .content a { color: var(--accent); text-decoration: none; }
                .content a:hover { text-decoration: underline; }
                .content pre {
                    background: #1e1e1e;
                    color: #d4d4d4;
                    padding: 16px;
                    border-radius: 8px;
                    overflow-x: auto;
                    font-size: 14px;
                }
                .content blockquote {
                    border-left: 3px solid var(--accent);
                    padding-left: 16px;
                    color: var(--secondary);
                    margin: 12px 0;
                }
                .content h1, .content h2, .content h3 {
                    margin: 20px 0 10px;
                }
                .source-link {
                    display: inline-block;
                    margin-top: 20px;
                    padding: 10px 20px;
                    background: var(--accent);
                    color: white;
                    border-radius: 8px;
                    text-decoration: none;
                    font-weight: 600;
                    font-size: 15px;
                }
            </style>
        </head>
        <body>
            <div class="meta">\(date)</div>
            <div class="content">
                \(desc)
                \(item.link != nil ? "<a href=\"\(item.link!)\" class=\"source-link\">Read Original</a>" : "")
            </div>
        </body>
        </html>
        """
    }
}

struct FeedWebView: UIViewRepresentable {
    let htmlContent: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.dataDetectorTypes = [.link]
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        view.scrollView.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        uiView.loadHTMLString(htmlContent, baseURL: nil)
    }
}

// MARK: - String HTML Helper

extension String {
    var strippedHTML: String {
        guard let data = self.data(using: .utf8) else { return self }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]
        if let attributed = try? NSAttributedString(data: data, options: options, documentAttributes: nil) {
            return attributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Fallback: basic regex strip
        return self.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}


// MARK: - FeedFry Web Flow (automated WKWebView)

/// SwiftUI wrapper that presents a full-screen WKWebView sheet.
/// Stage 1 (homepage form fill) runs silently in the background.
/// When the feedfry.com preview page is ready the webView is revealed
/// so the user can read the version options and tap their choice.
/// The resulting feedfry.com/rss/{hash} URL is intercepted and returned.
struct FeedFryWebFlowSheet: UIViewControllerRepresentable {
    let targetURL: String
    let incognito: Bool
    let onRSSURLFound: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = FeedFryWebFlowViewController(
            targetURL: targetURL,
            incognito: incognito,
            onRSSURLFound: onRSSURLFound,
            onCancel: onCancel
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .fullScreen
        return nav
    }

    func updateUIViewController(_ nav: UINavigationController, context: Context) {}
}

// MARK: - FeedFryWebFlowViewController

final class FeedFryWebFlowViewController: UIViewController,
                                           WKNavigationDelegate,
                                           WKScriptMessageHandler {

    // MARK: Dependencies
    private let targetURL: String
    private let incognito: Bool
    private let onRSSURLFound: (String) -> Void
    private let onCancel: () -> Void

    // MARK: State
    private var didFinish = false
    private var injectionCount = 0
    private let maxInjections = 8
    private var retryTimer: Timer?
    private var progressObserver: NSKeyValueObservation?
    /// How many times we've auto-submitted the homepage form. Capped so a site
    /// that bounces back to the homepage can't make us fill/submit forever.
    private var submitCount = 0
    private let maxSubmits = 2

    // feedfry.com/rss/{hex32} — the URL pattern we're hunting for
    private let rssPattern = #"feedfry\.com/rss/[a-f0-9]{8,}"#

    // MARK: UI
    private var webView: WKWebView!

    private lazy var accentColor = UIColor(red: 0.91, green: 0.42, blue: 0.14, alpha: 1)
    // Dark counterpart of the app's warm off-white background.
    private let darkBg = UIColor(red: 0.09, green: 0.085, blue: 0.08, alpha: 1)

    private lazy var progressBar: UIProgressView = {
        let p = UIProgressView(progressViewStyle: .bar)
        p.progressTintColor = accentColor
        p.trackTintColor    = .systemFill
        p.translatesAutoresizingMaskIntoConstraints = false
        return p
    }()

    private lazy var logoLabel: UILabel = {
        let l = UILabel()
        l.text = "feedfry"
        l.font = UIFont.monospacedSystemFont(ofSize: 28, weight: .bold)
        l.textColor = accentColor
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private lazy var spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .large)
        s.color = accentColor
        s.hidesWhenStopped = true
        s.startAnimating()
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    private lazy var statusLabel: UILabel = {
        let l = UILabel()
        l.text = "Connecting to FeedFry…"
        l.font = .systemFont(ofSize: 16, weight: .semibold)
        l.textColor = .label
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private lazy var subtitleLabel: UILabel = {
        let l = UILabel()
        l.text = "Submitting URL and analysing page structure"
        l.font = .systemFont(ofSize: 13)
        l.textColor = .secondaryLabel
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private lazy var domainLabel: UILabel = {
        let l = UILabel()
        l.text = URL(string: targetURL)?.host ?? targetURL
        l.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        l.textColor = .tertiaryLabel
        l.textAlignment = .center
        l.lineBreakMode = .byTruncatingMiddle
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    // MARK: Init

    init(targetURL: String,
         incognito: Bool,
         onRSSURLFound: @escaping (String) -> Void,
         onCancel: @escaping () -> Void) {
        self.targetURL = targetURL
        self.incognito = incognito
        self.onRSSURLFound = onRSSURLFound
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = darkBg

        setupNavigationBar()
        setupWebView()
        setupStatusUI()
        if incognito { purgeLegacyPersistedData() }
        startFeedFryFlow()
    }

    /// One-time cleanup: earlier builds used the default (persistent) WKWebView
    /// data store, so a device that already ran FeedFry may still have feedfry.com
    /// cookies/cache/localStorage sitting on disk from before incognito mode
    /// existed. Wipe those out so no old "bad return" can leak into a fresh run.
    private func purgeLegacyPersistedData() {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let stale = records.filter { $0.displayName.contains("feedfry") }
            guard !stale.isEmpty else { return }
            store.removeData(ofTypes: types, for: stale) {}
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        retryTimer?.invalidate()
        progressObserver?.invalidate()
    }

    // MARK: - Setup

    private func setupNavigationBar() {
        title = "FeedFry"
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = darkBg
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [
            .foregroundColor: UIColor.label,
            .font: UIFont.systemFont(ofSize: 14, weight: .semibold)
        ]
        navigationController?.navigationBar.standardAppearance   = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        navigationItem.leftBarButtonItem?.tintColor = .secondaryLabel
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "feedfry")
        if incognito {
            // An ephemeral store keeps this flow's cookies, cache, and
            // localStorage entirely in memory. Nothing is written to disk, so a
            // stale session, a previously-cached "bad return", or leftover state
            // from a failed attempt can never resurface the next time FeedFry
            // is opened — each run starts from a completely clean slate.
            config.websiteDataStore = .nonPersistent()
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        // Full-size but hidden — revealed when the preview page is ready for the user
        webView.isHidden = true
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // Overlay that covers the webView while automation is running.
    // Hidden once the preview page is ready for the user to interact with.
    private lazy var statusOverlay: UIView = {
        let v = UIView()
        v.backgroundColor = darkBg
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private func setupStatusUI() {
        view.addSubview(statusOverlay)
        NSLayoutConstraint.activate([
            statusOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            statusOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        [progressBar, logoLabel, spinner, statusLabel, subtitleLabel, domainLabel].forEach {
            statusOverlay.addSubview($0)
        }
        NSLayoutConstraint.activate([
            progressBar.topAnchor.constraint(equalTo: statusOverlay.safeAreaLayoutGuide.topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: statusOverlay.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: statusOverlay.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),

            logoLabel.centerXAnchor.constraint(equalTo: statusOverlay.centerXAnchor),
            logoLabel.centerYAnchor.constraint(equalTo: statusOverlay.centerYAnchor, constant: -100),

            spinner.centerXAnchor.constraint(equalTo: statusOverlay.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: logoLabel.bottomAnchor, constant: 32),

            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 20),
            statusLabel.leadingAnchor.constraint(equalTo: statusOverlay.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: statusOverlay.trailingAnchor, constant: -32),

            subtitleLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            subtitleLabel.leadingAnchor.constraint(equalTo: statusOverlay.leadingAnchor, constant: 32),
            subtitleLabel.trailingAnchor.constraint(equalTo: statusOverlay.trailingAnchor, constant: -32),

            domainLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 20),
            domainLabel.leadingAnchor.constraint(equalTo: statusOverlay.leadingAnchor, constant: 40),
            domainLabel.trailingAnchor.constraint(equalTo: statusOverlay.trailingAnchor, constant: -40),
        ])
    }

    // MARK: - FeedFry Flow

    private func startFeedFryFlow() {
        // feedfry.com accepts GET: /?url={encoded} which triggers feed creation
        guard let encoded = targetURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let startURL = URL(string: "https://feedfry.com/?url=\(encoded)") else {
            showError("Invalid URL — cannot connect to FeedFry.")
            return
        }

        progressObserver = webView.observe(\.estimatedProgress, options: .new) { [weak self] _, change in
            DispatchQueue.main.async {
                self?.progressBar.setProgress(Float(change.newValue ?? 0), animated: true)
            }
        }

        // Never sit on "Connecting…" forever: if automation hasn't surfaced a
        // preview or RSS URL by now, hand the page to the user.
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, !self.didFinish, self.webView.isHidden else { return }
            self.revealPreviewPage(manual: true)
        }

        var req = URLRequest(url: startURL)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent")
        webView.load(req)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let urlStr = action.request.url?.absoluteString,
           urlStr.range(of: rssPattern, options: .regularExpression) != nil {
            decisionHandler(.cancel)
            finish(with: urlStr)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentURL = webView.url?.absoluteString ?? ""

        // Already landed on the final RSS URL
        if currentURL.range(of: rssPattern, options: .regularExpression) != nil {
            finish(with: currentURL)
            return
        }

        guard currentURL.contains("feedfry.com") else { return }
        scheduleAutomation(currentURL: currentURL)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        // Ignore cancelled navigations (we cancel when we detect the RSS URL)
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        showError("Network error: \(error.localizedDescription)")
    }

    // MARK: - JS Automation

    /// Schedule the automation injection with a small delay to let the DOM settle,
    /// then schedule a retry in case the page re-renders asynchronously.
    private func scheduleAutomation(currentURL: String) {
        retryTimer?.invalidate()
        injectionCount = 0

        // Initial injection after DOM settles
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.injectAutomation(currentURL: currentURL, attempt: 1)
        }
    }

    private func injectAutomation(currentURL: String, attempt: Int) {
        guard !didFinish else { return }
        guard attempt <= maxInjections else {
            // Automation ran out of attempts without finding anything it
            // recognises (site layout changed?). Let the user finish by hand.
            revealPreviewPage(manual: true)
            return
        }
        let allowSubmit = submitCount < maxSubmits

        let escaped = targetURL
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'",    with: "\\'")

        let js = """
        (function() {
            // ── Stage 1: feedfry.com homepage — fill the URL and submit ─────────
            var allowSubmit = \(allowSubmit ? "true" : "false");
            var inp = document.querySelector(
                'input[name="url"], input[type="url"], input[type="text"][placeholder], input.url-input'
            );
            // The ?url= param usually pre-fills the field, so don't require it to be empty.
            if (inp && allowSubmit) {
                inp.value = '\(escaped)';
                ['input','change'].forEach(function(evName) {
                    inp.dispatchEvent(new Event(evName, { bubbles: true }));
                });
                var form = inp.closest('form');
                if (form) { form.submit(); return 'submitted_form'; }
                // No form — find the submit button
                var btn = document.querySelector(
                    'button[type="submit"], input[type="submit"], button.submit-btn'
                );
                if (!btn) {
                    // Last resort: any button whose text mentions "create"
                    var all = Array.from(document.querySelectorAll('button'));
                    btn = all.find(function(b) {
                        return /create|generate|submit|go/i.test(b.textContent);
                    });
                }
                if (btn) { btn.click(); return 'clicked_submit'; }
            }

            // ── Stage 2: preview page detected — let the user choose a version ──
            // Do NOT auto-click. Signal the host app to reveal the webView.
            var versionButtons = Array.from(document.querySelectorAll('button, a, input[type="submit"]'))
                .filter(function(el) {
                    return /create feed from this version/i.test(el.textContent || el.value || '');
                });
            if (versionButtons.length > 0) {
                window.webkit.messageHandlers.feedfry.postMessage({ event: 'preview_ready' });
                return 'preview_ready';
            }

            // ── Stage 3: scan page content for the RSS URL pattern ───────────
            var haystack = document.body ? document.body.innerHTML : '';
            var match = haystack.match(/feedfry\\.com\\/rss\\/[a-f0-9]{8,}/);
            if (match) {
                var rssURL = match[0].startsWith('http') ? match[0] : 'https://' + match[0];
                window.webkit.messageHandlers.feedfry.postMessage({ event: 'rss_found', url: rssURL });
                return 'found_in_html';
            }

            return 'nothing_yet';
        })();
        """

        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, !self.didFinish else { return }
            let resultStr = (result as? String) ?? ""

            if resultStr == "submitted_form" || resultStr == "clicked_submit" {
                self.submitCount += 1
            }

            if resultStr == "nothing_yet" || resultStr.isEmpty {
                // Schedule a retry with increasing delay
                let delay = Double(attempt) * 0.8
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.didFinish else { return }
                    self.injectAutomation(currentURL: currentURL, attempt: attempt + 1)
                }
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ ucc: WKUserContentController,
                                didReceive message: WKScriptMessage) {
        guard message.name == "feedfry",
              let body = message.body as? [String: String],
              let event = body["event"] else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch event {
            case "preview_ready":
                self.revealPreviewPage()
            case "rss_found":
                if let url = body["url"] { self.finish(with: url) }
            default:
                break
            }
        }
    }

    // MARK: - Preview Page Reveal

    private func revealPreviewPage(manual: Bool = false) {
        guard !didFinish, webView.isHidden else { return }

        // Update nav bar hint
        title = manual ? "Create the feed, then wait" : "Choose a version"
        navigationItem.leftBarButtonItem?.tintColor = .secondaryLabel

        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) {
            self.statusOverlay.alpha = 0
        } completion: { _ in
            self.statusOverlay.isHidden = true
            self.webView.isHidden = false
        }
    }

    // MARK: - Completion / Error

    private func finish(with rssURL: String) {
        guard !didFinish else { return }
        didFinish = true
        retryTimer?.invalidate()
        progressObserver?.invalidate()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // If the user was looking at the preview webView, slide a success
            // overlay back in so they get clear visual confirmation.
            if !self.webView.isHidden {
                self.statusLabel.text   = "Feed created!"
                self.subtitleLabel.text = rssURL
                self.spinner.stopAnimating()
                self.statusOverlay.alpha = 0
                self.statusOverlay.isHidden = false
                UIView.animate(withDuration: 0.25) { self.statusOverlay.alpha = 1 }
            } else {
                self.statusLabel.text   = "Feed created!"
                self.subtitleLabel.text = rssURL
                self.spinner.stopAnimating()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.onRSSURLFound(rssURL)
            }
        }
    }

    private func showError(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.spinner.stopAnimating()
            self?.statusLabel.text  = "Could not generate feed"
            self?.subtitleLabel.text = message
        }
    }

    @objc private func cancelTapped() {
        retryTimer?.invalidate()
        progressObserver?.invalidate()
        onCancel()
    }
}
