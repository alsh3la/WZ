//
//  BrowserSuggestionKind.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  BrowserSuggestions.swift
//  Grim
//
//  Address-bar suggestions for the in-app browser.
//
//  Ranking: bookmarks and visited pages first (host/URL prefix matches, then
//  title matches, boosted by visit count + recency), then Google search
//  completions. With an empty query it shows top sites instead. Nothing here
//  writes anything: history and bookmarks are only read from
//  BrowserSettingsStore, and remote completions use an ephemeral session.
//
//  Requires iOS 17+.
//

import SwiftUI

// MARK: - Model

enum BrowserSuggestionKind: Equatable {
    case bookmark, history, search, url, remote
}

struct BrowserSuggestion: Identifiable, Equatable {
    let kind: BrowserSuggestionKind
    let title: String
    let detail: String?
    /// Set for bookmark / history rows; nil for "search" / "go to" / remote rows.
    let url: URL?
    /// What gets put in the address field (tap the ↖ arrow, or submit).
    let fillText: String
    var score: Double = 0

    var id: String { "\(kind)-\(url?.absoluteString ?? fillText)" }

    var symbol: String {
        switch kind {
        case .bookmark: return "bookmark.fill"
        case .history:  return "clock.arrow.circlepath"
        case .search, .remote: return "magnifyingglass"
        case .url:      return "arrow.up.right"
        }
    }

    var accent: Color {
        switch kind {
        case .bookmark: return Design.sky
        case .history:  return Design.cyan
        case .search, .remote: return Color.white.opacity(0.7)
        case .url:      return Design.cyan
        }
    }

    var badge: String? {
        switch kind {
        case .bookmark: return "BOOKMARK"
        case .history:  return "HISTORY"
        default:        return nil
        }
    }
}

// MARK: - Engine

@MainActor
final class BrowserSuggestionEngine: ObservableObject {
    @Published private(set) var items: [BrowserSuggestion] = []

    private var currentQuery = ""
    private var typedRow: BrowserSuggestion?
    private var local: [BrowserSuggestion] = []
    private var remote: [BrowserSuggestion] = []
    private var remoteTask: Task<Void, Never>?
    private let session = URLSession(configuration: .ephemeral)
    /// Typing in a private tab: no remote suggestions unless Settings › Search allows them.
    var isPrivate = false

    // MARK: API

    func update(query raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        currentQuery = q
        remote = []
        remoteTask?.cancel()

        local = Self.rankLocal(query: q)
        typedRow = q.isEmpty ? nil : Self.typedRow(for: q)
        rebuild()

        if !q.isEmpty { fetchRemote(q) }
    }

    func cancel() {
        remoteTask?.cancel()
        currentQuery = ""
        local = []; remote = []; typedRow = nil
        items = []
    }

    // MARK: Compose

    private func rebuild() {
        var out: [BrowserSuggestion] = []

        if currentQuery.isEmpty {
            out = Array(local.prefix(8))
        } else {
            var rest = local
            // A strong history/bookmark hit (host or URL prefix) outranks the typed row.
            if let top = rest.first, top.score >= 120 {
                out.append(top)
                rest.removeFirst()
            }
            if let typed = typedRow { out.append(typed) }
            out.append(contentsOf: rest.prefix(5))

            let seen = Set(out.map { $0.title.lowercased() } + [currentQuery.lowercased()])
            out.append(contentsOf: remote.filter { !seen.contains($0.title.lowercased()) }.prefix(4))
        }
        items = Array(out.prefix(9))
    }

    // MARK: Remote completions

    private func fetchRemote(_ q: String) {
        remoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)   // debounce
            guard !Task.isCancelled, let self else { return }

            let extras = BrowserExtras.shared
            guard extras.suggestionsAllowed(inPrivate: self.isPrivate),
                  let url = extras.searchEngine.suggestionsURL(for: q),
                  let (data, _) = try? await self.session.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count > 1, let list = json[1] as? [String] else { return }

            guard !Task.isCancelled, self.currentQuery == q else { return }
            self.remote = list.prefix(6).map {
                BrowserSuggestion(kind: .remote, title: $0, detail: nil, url: nil, fillText: $0)
            }
            self.rebuild()
        }
    }

    // MARK: Typed row

    private static func typedRow(for q: String) -> BrowserSuggestion {
        let lower = q.lowercased()
        let hasSpaces = q.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        let looksLikeURL = !hasSpaces && (q.contains("://") || q.contains(".") || lower.hasPrefix("localhost"))
        return looksLikeURL
            ? BrowserSuggestion(kind: .url, title: q, detail: "Go to address", url: nil, fillText: q)
            : BrowserSuggestion(kind: .search, title: q, detail: "Search \(BrowserExtras.shared.searchEngine.name)",
                                url: nil, fillText: q)
    }

    // MARK: Local ranking (bookmarks + history)

    private struct Candidate {
        var title: String
        var url: URL
        var isBookmark: Bool
        var visits: Int
        var last: Date?
    }

    private static func key(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        if path.hasSuffix("/") { path.removeLast() }
        return host + path + (url.query.map { "?" + $0 } ?? "")
    }

    private static func flatten(_ nodes: [BookmarkNode]) -> [BookmarkNode] {
        nodes.flatMap { $0.isFolder ? flatten($0.children) : [$0] }
    }

    private static func rankLocal(query q: String) -> [BrowserSuggestion] {
        let store = BrowserSettingsStore.shared
        var map: [String: Candidate] = [:]

        for entry in store.history {                       // newest first
            let k = key(entry.url)
            if var c = map[k] {
                c.visits += 1
                map[k] = c
            } else {
                map[k] = Candidate(title: entry.title, url: entry.url, isBookmark: false,
                                   visits: 1, last: entry.visitedAt)
            }
        }
        for node in flatten(store.bookmarks) {
            guard let url = node.url else { continue }
            let k = key(url)
            if var c = map[k] {
                c.isBookmark = true
                c.title = node.title
                map[k] = c
            } else {
                map[k] = Candidate(title: node.title, url: url, isBookmark: true, visits: 0, last: node.date)
            }
        }

        let now = Date()
        let lower = q.lowercased()
        let tokens = lower.split(separator: " ").map(String.init)
        var out: [BrowserSuggestion] = []

        for (k, c) in map {
            let ageDays = max(0, now.timeIntervalSince(c.last ?? .distantPast) / 86_400)
            var score = Double(c.visits) * 3 + 30 / (1 + min(ageDays, 365))
            if c.isBookmark { score += 60 }

            if !tokens.isEmpty {
                let titleL = c.title.lowercased()
                let hay = titleL + " " + k + " " + c.url.absoluteString.lowercased()
                guard tokens.allSatisfy({ hay.contains($0) }) else { continue }

                if k.hasPrefix(lower) { score += 120 }
                else if titleL.hasPrefix(lower) { score += 80 }
                else if titleL.split(separator: " ").contains(where: { $0.hasPrefix(tokens[0]) }) { score += 45 }
                else { score += 15 }
            }

            var host = c.url.host ?? c.url.absoluteString
            if host.hasPrefix("www.") { host.removeFirst(4) }
            out.append(BrowserSuggestion(kind: c.isBookmark ? .bookmark : .history,
                                         title: c.title.isEmpty ? host : c.title,
                                         detail: host,
                                         url: c.url,
                                         fillText: c.url.absoluteString,
                                         score: score))
        }
        return out.sorted { $0.score > $1.score }
    }
}

// MARK: - Panel

/// Full-width list shown under the address bar while it is focused.
struct BrowserSuggestionsPanel: View {
    @ObservedObject var engine: BrowserSuggestionEngine
    /// Empty = the field hasn't been edited yet (show top sites).
    let query: String
    let onSelect: (BrowserSuggestion) -> Void
    let onFill: (BrowserSuggestion) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.78))
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if query.isEmpty, !engine.items.isEmpty {
                        HStack {
                            Text("TOP SITES")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(Design.signatureGradient)
                                .tracking(1.2)
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .transition(.opacity)
                    }

                    ForEach(Array(engine.items.enumerated()), id: \.element.id) { index, item in
                        BrowserSuggestionRow(item: item, index: index, onSelect: onSelect, onFill: onFill)
                            .transition(.asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .opacity))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: engine.items)
            }
        }
    }
}

private struct BrowserSuggestionRow: View {
    let item: BrowserSuggestion
    let index: Int
    let onSelect: (BrowserSuggestion) -> Void
    let onFill: (BrowserSuggestion) -> Void

    @State private var appeared = false

    var body: some View {
        HStack(spacing: 4) {
            Button { onSelect(item) } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(item.accent.opacity(0.16))
                        .frame(width: 36, height: 36)
                        .overlay(
                            Image(systemName: item.symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(item.accent)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let badge = item.badge {
                                Text(badge)
                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                                    .foregroundColor(item.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(item.accent.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                            if let detail = item.detail {
                                Text(detail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(Design.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Autocomplete: drop the suggestion into the field without loading it.
            Button { onFill(item) } label: {
                Image(systemName: "arrow.up.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Design.textTertiary)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.leading, 48)
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 10)
        .onAppear {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85).delay(Double(min(index, 8)) * 0.03)) {
                appeared = true
            }
        }
    }
}
