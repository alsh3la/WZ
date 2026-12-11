//
//  LiveIntelligenceViews.swift
//  UI — mode chip, status line, and expandable sources under answers.
//
//  Uses Grim's existing design tokens (menuTokens, AccentThemeManager): calm dark surfaces,
//  one accent colour, small type. Nothing here shouts; details live behind a tap.
//

import SwiftUI
import WebKit

// MARK: - Mode chip (composer)

struct IntelligenceModeMenu: View {
    @ObservedObject private var intel = IntelligenceSettings.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        Menu {
            Picker("Intelligence", selection: $intel.mode) {
                ForEach(IntelligenceMode.allCases) { mode in
                    Label {
                        Text(mode.title)
                        Text(mode.explanation)
                    } icon: {
                        Image(systemName: mode.symbol)
                    }
                    .tag(mode)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: intel.mode.symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(intel.mode.shortTitle)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.6)
            }
            .foregroundColor(intel.mode == .knowledge ? tokens.colors.textSecondary : accentManager.current.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        }
        .accessibilityLabel("Intelligence mode: \(intel.mode.title)")
    }
}

// MARK: - Status line (replaces "Thinking…" while a turn runs)

struct LiveStatusIndicator: View {
    var stage: IntelligenceStage?
    @Environment(\.menuTokens) private var tokens
    /// While the browser agent works: "Searching DuckDuckGo for …", "Reading bbc.com (2)".
    @ObservedObject private var research = BrowserResearchSession.shared

    private var detail: String? {
        guard research.isActive, !research.statusText.isEmpty,
              stage == .searching || stage == .readingSources else { return nil }
        return research.statusText
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if let stage {
                Image(systemName: stage.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tokens.colors.textSecondary)
                Text((detail ?? stage.label) + "…")
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Thinking…")
            }
        }
        .font(tokens.typography.subtitle)
        .foregroundColor(tokens.colors.textSecondary)
        .padding(.leading, 2)
        .animation(.easeInOut(duration: 0.2), value: stage)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sources under an answer

struct SourceCitationsView: View {
    let provenance: AIProvenance
    var canRefresh: Bool = false
    var onRefresh: () -> Void = {}
    /// Opens the web sources as tabs in Grim's browser. Nil hides the button.
    var onOpenInTabs: (([URL]) -> Void)? = nil

    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @State private var expanded = false

    private var accent: Color { accentManager.current.accent }

    // MARK: Badge

    private var badge: (symbol: String, text: String, tint: Color) {
        switch provenance.kind {
        case .liveSources, .cachedSources:
            let n = provenance.sources.count
            let base = "\(provenance.kind == .cachedSources ? "Cached sources" : "Live sources used") · \(n)"
            switch provenance.overall {
            case .verified:          return ("checkmark.seal", base + " · Verified", accent)
            case .conflicting:       return ("exclamationmark.triangle", base + " · Sources disagree", .orange)
            case .partiallyVerified: return ("globe", base + " · Partly verified", accent)
            case .unverified, .noSources: return ("questionmark.circle", base + " · Unable to verify", tokens.colors.textSecondary)
            }
        case .staleCache:
            return ("clock.badge.exclamationmark", "Expired cache · may be outdated", .orange)
        case .noReliableResults:
            return ("questionmark.circle", "Searched · no reliable sources found", tokens.colors.textSecondary)
        case .searchUnavailable:
            return ("wifi.exclamationmark", "Unable to search · answered from model knowledge", tokens.colors.textSecondary)
        case .knowledgeMayBeOutdated:
            return ("brain", "Knowledge only · may be outdated", tokens.colors.textSecondary)
        case .knowledgeOnly:
            return ("brain", "From model knowledge", tokens.colors.textSecondary)
        }
    }

    private var hasDetails: Bool {
        !provenance.sources.isEmpty || !provenance.notes.isEmpty || !provenance.conflicts.isEmpty || provenance.retrievalMethod != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                guard hasDetails else { return }
                withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: badge.symbol).font(.system(size: 10, weight: .bold))
                    Text(badge.text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    if hasDetails {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold)).opacity(0.6)
                    }
                }
                .foregroundColor(badge.tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(tokens.colors.groupBackground))
            }
            .buttonStyle(.plain)
            .accessibilityHint(hasDetails ? "Shows sources" : "")

            if expanded {
                details
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Google's terms require showing Search Suggestions when grounding returned them.
            if let html = provenance.searchSuggestionsHTML, !html.isEmpty {
                SearchSuggestionsView(html: html)
                    .frame(height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let method = provenance.retrievalMethod {
                meta("Retrieved via \(method)" + (provenance.retrievedAt.map { " · \(Self.time($0))" } ?? ""))
            }
            if let expires = provenance.cacheExpiresAt {
                meta(expires > Date() ? "Fresh until \(Self.time(expires))" : "Expired \(Self.time(expires))")
            }
            if !provenance.searchQueries.isEmpty {
                meta("Searched for: " + provenance.searchQueries.prefix(3).joined(separator: " · "))
            }

            if !provenance.conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(provenance.conflicts, id: \.self) { c in
                        Label(c, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                    }
                }
            }

            ForEach(provenance.sources) { source in
                sourceRow(source)
            }

            ForEach(provenance.notes, id: \.self) { note in
                meta(note)
            }
            if !provenance.unknownCitations.isEmpty {
                meta("Removed citations that matched no source: " + provenance.unknownCitations.joined(separator: ", "))
            }

            let webURLs = provenance.sources.filter { $0.origin != .deviceClock }.map(\.displayURL)
                .filter { $0.scheme == "https" }
            if let onOpenInTabs, webURLs.count > 0 {
                Button { onOpenInTabs(Array(webURLs.prefix(6))) } label: {
                    Label(webURLs.count == 1 ? "Open source in a browser tab" : "Open \(min(webURLs.count, 6)) sources in browser tabs",
                          systemImage: "square.on.square")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(accent)
                }
                .buttonStyle(.plain)
            }

            if canRefresh {
                Button(action: onRefresh) {
                    Label("Refresh sources", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .strokeBorder(tokens.colors.divider, lineWidth: 0.5))
    }

    private func sourceRow(_ s: RetrievedSource) -> some View {
        Link(destination: s.displayURL) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(s.id.replacingOccurrences(of: "S", with: ""))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(s.cited == true ? .white : tokens.colors.textSecondary)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Circle().fill(s.cited == true ? accent : tokens.colors.divider))
                    Text(s.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Text(s.domain)
                    .font(.system(size: 11))
                    .foregroundColor(accent.opacity(0.85))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    statusPill(s.verification)
                    Text(s.authority.label)
                    Text("·")
                    Text(s.publishedAt.map { "Published \(Self.day($0))" } ?? "Publication date unknown")
                }
                .font(.system(size: 10))
                .foregroundColor(tokens.colors.textSecondary)
                Text("Retrieved \(Self.time(s.retrievedAt)) · \(s.origin.label)")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.colors.textSecondary.opacity(0.8))
                if s.has(.suspectedPromptInjection) {
                    Label("Contained instruction-like text (ignored)", systemImage: "shield.lefthalf.filled")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
                if s.has(.snippetOnly) {
                    Label(s.has(.humanCheckRequired) ? "Site asked for a human check · search snippet only"
                          : s.has(.blockedByRobots) ? "Site asks tools not to read it · search snippet only"
                          : s.has(.fetchFailed) ? "Page couldn’t be read · search snippet only"
                          : "Search snippet only (page not opened)", systemImage: "text.quote")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.colors.textSecondary)
                }
                if s.has(.loginRequired) {
                    Label("Page needs a sign-in · only the public part was read", systemImage: "lock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
                if s.origin == .weatherAPI {
                    // Open-Meteo licence (CC BY 4.0) requires attribution.
                    Text("Weather data by Open-Meteo.com")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.colors.textSecondary)
                }
                if s.has(.possiblyOutdated) {
                    Label("May be outdated", systemImage: "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private func statusPill(_ v: VerificationStatus) -> some View {
        let color: Color = {
            switch v {
            case .verified: return accent
            case .conflicting: return .orange
            case .singleSource, .unverified: return tokens.colors.textSecondary
            }
        }()
        return Text(v.label)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(color.opacity(0.6), lineWidth: 0.5))
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(tokens.colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func time(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }
    private static func day(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }
}

// MARK: - Google Search Suggestions

/// Renders searchEntryPoint.renderedContent (HTML + CSS supplied by Google). JavaScript is off;
/// taps go through SwiftUI's openURL, which GeminiChatView routes to the in-app browser.
struct SearchSuggestionsView: UIViewRepresentable {
    let html: String
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator(open: { openURL($0) }) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = true
        view.scrollView.showsHorizontalScrollIndicator = false
        view.scrollView.bounces = false
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.open = { openURL($0) }
        guard context.coordinator.loadedHTML != html else { return }
        context.coordinator.loadedHTML = html
        let page = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="color-scheme" content="dark light"><style>body{margin:0;background:transparent}</style></head>
        <body>\(html)</body></html>
        """
        view.loadHTMLString(page, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var open: (URL) -> Void
        var loadedHTML: String?
        init(open: @escaping (URL) -> Void) { self.open = open }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
            guard let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return (.allow, preferences)      // the initial loadHTMLString (about:blank)
            }
            await MainActor.run { open(url) }
            return (.cancel, preferences)
        }
    }
}
