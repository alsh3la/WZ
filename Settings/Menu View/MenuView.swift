//
//  MenuView.swift
//  Grim
//
//  Menu tab: entry point for app tools & settings.
//
//  Card UI (same as the GitHub and Edge Push screens; pieces from EdgePushUI.swift):
//    • Gradient greeting eyebrow + large title header, gradient-ringed avatar → Settings
//      (the greeting, avatar ring and app-name footer keep the token gradient)
//    • Search field + list ⇄ grid toggle
//    • Quick Access card: pinned tools; long-press a tile to Move Left / Right or Unpin
//    • One collapsible card per group, in this order:
//        AI · Media · Downloads & Web · Developer · Utilities · General
//      (collapsed cards are remembered in "Menu.collapsedCards")
//    • While searching, a single Results card; Return opens a single match
//    • App name / version footer
//
//  Kept: live search, Quick Access pins ("Menu.pinned"), layout ("Menu.layout"),
//  staggered reveal, haptics, every destination.
//

import SwiftUI
import UIKit

// MARK: - Menu Route

enum MenuRoute: String, Hashable {
    case lyricsCorrector
    case tineyeSearch
    case ADM
    case rsChat
    case photoExport
    case videoManager
    case subDLTester
    case github
    case countdowns
    case bookmarks
    case gemini
    case freeAI
    case cleaner
    case settings
    case linkInspector
    case screenMeter
    case pcRemote
    case car
    case edgePush
    case apiManager
    case cloudflareWorkers
}

// MARK: - VideoManagerView

private struct VideoManagerView: UIViewControllerRepresentable {
    /// MainTab's measured tab bar height. A SwiftUI safeAreaInset doesn't reach UIKit
    /// here, so it's handed straight to the controller (selection bar + scroll insets).
    var bottomInset: CGFloat = 0

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = VideoViewController()
        vc.bottomInset = bottomInset
        return UINavigationController(rootViewController: vc)
    }
    func updateUIViewController(_ nav: UINavigationController, context: Context) {
        (nav.viewControllers.first as? VideoViewController)?.bottomInset = bottomInset
    }
}

// MARK: - SubDLTesterView

/// Bridges the UIKit-based SubDLTestingViewController into SwiftUI.
private struct SubDLTesterView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: SubDLTestingViewController())
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

// MARK: - Swipe-Back Gesture Enabler

/// Hiding the navigation bar can silently disable UIKit's interactive
/// swipe-to-go-back gesture on some iOS versions since it's normally tied
/// to the (now-invisible) back button. This re-enables it explicitly so
/// swipe-to-exit keeps working even with the bar hidden.
private struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        DispatchQueue.main.async {
            uiViewController.parent?.navigationController?
                .interactivePopGestureRecognizer?.delegate = context.coordinator
            uiViewController.parent?.navigationController?
                .interactivePopGestureRecognizer?.isEnabled = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

private extension View {
    /// Attaches the swipe-back enabler as an invisible background helper.
    func enableSwipeBack() -> some View {
        background(SwipeBackEnabler().frame(width: 0, height: 0))
    }
}

// MARK: - Groups

/// Tool groups, in screen order. Each group is one card.
private enum MenuGroup: String, CaseIterable, Identifiable {
    case ai, media, web, developer, utilities, general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ai:        return "AI"
        case .media:     return "Media"
        case .web:       return "Downloads & Web"
        case .developer: return "Developer"
        case .utilities: return "Utilities"
        case .general:   return "General"
        }
    }

    var icon: String {
        switch self {
        case .ai:        return "sparkles"
        case .media:     return "play.square.stack"
        case .web:       return "arrow.down.circle"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .utilities: return "wrench.and.screwdriver"
        case .general:   return "gearshape"
        }
    }
}

// MARK: - Row Model

/// One tool's static content. Kept as data so list, grid, search and Quick Access all render
/// from one source.
private struct MenuToolRow: Identifiable {
    let id: MenuRoute
    let group: MenuGroup
    let icon: String
    let title: String
    let subtitle: String
}

private enum MenuLayoutStyle: String {
    case list
    case grid
}

// MARK: - Menu View

struct MenuView: View {
    @Binding var path: NavigationPath
    var bottomInset: CGFloat = 0
    var tokens: MenuTokenProviding = DefaultMenuTokens()
    /// App-wide download engine (shared with the Browser tab).
    var downloadEngine: MultipartDownloadEngine? = nil

    @StateObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("Menu.layout") private var layoutRaw = MenuLayoutStyle.list.rawValue
    /// Comma-separated `MenuRoute` raw values, in Quick Access order.
    @AppStorage("Menu.pinned") private var pinnedRaw = ""
    /// Comma-separated card ids ("quick" or a `MenuGroup` raw value) that are collapsed.
    @AppStorage("Menu.collapsedCards") private var collapsedRaw = ""
    /// Toggled from Settings → Background → "Show on Menu".
    @AppStorage("settings.showBackgroundOnMenu") private var showBackgroundOnMenu = true

    @State private var query = ""
    @State private var appeared = false
    @FocusState private var searchFocused: Bool

    /// Every tool, grouped and ordered as shown.
    private let allRows: [MenuToolRow] = [
        // AI
        .init(id: .gemini, group: .ai, icon: "sparkles", title: "Gemini",
              subtitle: "AI assistant with your documents"),
        .init(id: .freeAI, group: .ai, icon: "bolt.circle", title: "Free.ai",
              subtitle: "Free AI chat · 575 models"),
        // Media
        .init(id: .lyricsCorrector, group: .media, icon: "waveform", title: "Lyrics Timestamp Corrector",
              subtitle: "Upload & correct synced lyrics"),
        .init(id: .subDLTester, group: .media, icon: "captions.bubble", title: "Subtitles",
              subtitle: "Search & download via SubDL"),
        .init(id: .videoManager, group: .media, icon: "play.rectangle.on.rectangle", title: "Video Cleaner",
              subtitle: "Clean Local Videos"),
        .init(id: .photoExport, group: .media, icon: "photo.on.rectangle.angled", title: "Export Photos",
              subtitle: "Back up your library to a ZIP"),
        .init(id: .tineyeSearch, group: .media, icon: "arrow.2.squarepath", title: "Reverse Search",
              subtitle: "Reverse image search with save"),
        .init(id: .car, group: .media, icon: "car", title: "Car",
              subtitle: "Send songs & covers to Bluetooth+"),
        // Downloads & Web
        .init(id: .ADM, group: .web, icon: "arrow.down.circle", title: "ADM",
              subtitle: "Advanced download manager"),
        .init(id: .linkInspector, group: .web, icon: "scope", title: "Link Inspector",
              subtitle: "Redirects, size, type & resume support"),
        .init(id: .bookmarks, group: .web, icon: "bookmark", title: "Bookmarks",
              subtitle: "Temporary links from the share sheet"),
        // Developer
        .init(id: .github, group: .developer, icon: "arrow.up.to.line", title: "RS GitHub",
              subtitle: "Releases, clones & update Gist"),
        .init(id: .edgePush, group: .developer, icon: "icloud.and.arrow.up", title: "Edge Push",
              subtitle: "Cloudflare Worker KV · push & manage keys"),
        .init(id: .apiManager, group: .developer, icon: "key.fill", title: "API Manager",
              subtitle: "Keys, R2 sync & status"),
        .init(id: .cloudflareWorkers, group: .developer, icon: "bolt.horizontal.circle", title: "Cloudflare Workers",
              subtitle: "List, edit & deploy Workers"),
        // Utilities
        .init(id: .pcRemote, group: .utilities, icon: "desktopcomputer", title: "Remote Control",
              subtitle: "See and control your PC from here"),
        .init(id: .rsChat, group: .utilities, icon: "bubble.left.and.bubble.right", title: "RS Chat",
              subtitle: "Local-network chat & file sharing"),
        .init(id: .countdowns, group: .utilities, icon: "timer", title: "Countdowns",
              subtitle: "Live timers & calendar import"),
        .init(id: .screenMeter, group: .utilities, icon: "camera.metering.center.weighted", title: "Screen Meter",
              subtitle: "Measure a PC screen for Grim PC Health"),
        .init(id: .cleaner, group: .utilities, icon: "sparkles.rectangle.stack", title: "Cleaner",
              subtitle: "Clear caches & temp files · largest files"),
        // General
        .init(id: .settings, group: .general, icon: "gearshape", title: "Settings",
              subtitle: "Profile picture & background"),
    ]

    // MARK: Derived State

    private var layout: MenuLayoutStyle { MenuLayoutStyle(rawValue: layoutRaw) ?? .list }

    private var toolCount: Int { allRows.filter { $0.group != .general }.count }

    private var pinnedIDs: [MenuRoute] {
        pinnedRaw.split(separator: ",").compactMap { MenuRoute(rawValue: String($0)) }
    }

    private var pinnedRows: [MenuToolRow] {
        pinnedIDs.compactMap { id in allRows.first { $0.id == id } }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var searchResults: [MenuToolRow] {
        allRows.filter { row in
            row.title.localizedCaseInsensitiveContains(trimmedQuery)
                || row.subtitle.localizedCaseInsensitiveContains(trimmedQuery)
                || row.group.title.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private func rows(in group: MenuGroup) -> [MenuToolRow] { allRows.filter { $0.group == group } }

    private var shown: Bool { appeared || reduceMotion }

    /// Group colour (icon symbols only; tiles stay neutral).
    private func tint(_ group: MenuGroup) -> MenuAccentColors {
        switch group {
        case .ai:        return tokens.colors.accents.purple
        case .media:     return tokens.colors.accents.coral
        case .web:       return tokens.colors.accents.blue
        case .developer: return tokens.colors.accents.teal
        case .utilities: return tokens.colors.accents.amber
        case .general:   return tokens.colors.accents.neutral
        }
    }

    // MARK: Collapse

    private var collapsedSet: Set<String> {
        Set(collapsedRaw.split(separator: ",").map(String.init))
    }

    private func collapsedBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { collapsedSet.contains(id) },
            set: { collapsed in
                var set = collapsedSet
                if collapsed { set.insert(id) } else { set.remove(id) }
                collapsedRaw = set.sorted().joined(separator: ",")
            }
        )
    }

    // MARK: Body

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    searchRow
                    cards
                    versionFooter
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .animation(.snappy(duration: 0.3), value: isSearching)
                .animation(.snappy(duration: 0.3), value: layoutRaw)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            // MainTab measures the tab bar and passes it in as `bottomInset`; a nested
            // NavigationStack doesn't inherit the bar's safe-area reservation, so the
            // last row was scrolling underneath it. Reserve the space here, same as
            // every pushed destination below does.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: bottomInset)
            }
            .menuScreenBackground(image: showBackgroundOnMenu ? settingsStore.backgroundImage : nil)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MenuRoute.self) { route in
                destination(for: route)
            }
            .onAppear { appeared = true }
            .sensoryFeedback(.selection, trigger: layoutRaw)
            .sensoryFeedback(.impact(weight: .medium), trigger: pinnedRaw)
        }
        // Pushed screens (Drive Sync, etc.) inherit the measured tab bar height,
        // so their last rows scroll clear of the floating tab bar.
        .environment(\.streamBottomInset, bottomInset)
        .menuTokens(tokens)
    }

    /// The cards, type-erased so the body stays small.
    private var cards: AnyView {
        if isSearching {
            let results = searchResults
            if results.isEmpty { return AnyView(emptyState) }
            return AnyView(
                EdgeCard("Results", icon: "magnifyingglass", tint: tokens.colors.accents.blue,
                         subtitle: "\(results.count) match\(results.count == 1 ? "" : "es") · Return opens a single match") {
                    MenuToolList(rows: results, layout: layout, pinned: Set(pinnedIDs), tint: tint,
                                 onTogglePin: togglePin, onOpen: open)
                }
                .transition(.opacity)
            )
        }
        return AnyView(
            VStack(alignment: .leading, spacing: 14) {
                MenuQuickAccessCard(rows: pinnedRows, collapsed: collapsedBinding("quick"), tint: tint,
                                    onTogglePin: togglePin, onMove: movePin, onOpen: open)
                    .edgeAppear(0, shown: shown)

                ForEach(Array(MenuGroup.allCases.enumerated()), id: \.element) { index, group in
                    let groupRows = rows(in: group)
                    if !groupRows.isEmpty {
                        EdgeCard(group.title, icon: group.icon, tint: tint(group),
                                 subtitle: groupSubtitle(group, groupRows),
                                 collapsed: collapsedBinding(group.rawValue)) {
                            MenuToolList(rows: groupRows, layout: layout, pinned: Set(pinnedIDs), tint: tint,
                                         onTogglePin: togglePin, onOpen: open)
                        }
                        .edgeAppear(index + 1, shown: shown)
                    }
                }

                Text("Touch & hold a tool to pin it to Quick Access. Tap a card's header to collapse it.")
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .padding(.horizontal, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .transition(.opacity)
        )
    }

    private func groupSubtitle(_ group: MenuGroup, _ rows: [MenuToolRow]) -> String {
        let pinned = rows.filter { pinnedIDs.contains($0.id) }.count
        let count = "\(rows.count) tool\(rows.count == 1 ? "" : "s")"
        return pinned > 0 ? "\(count) · \(pinned) pinned" : count
    }

    private func open(_ id: MenuRoute) {
        searchFocused = false
        path.append(id)
    }

    // MARK: Header

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Good night"
        }
    }

    private var eyebrowText: String {
        let name = settingsStore.userName.trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? greeting : "\(greeting), \(name)").uppercased()
    }

    private var headerSummary: String {
        let tools = "\(toolCount) tools"
        let pinned = pinnedRows.count
        return pinned > 0 ? "\(tools) · \(pinned) pinned" : tools
    }

    /// Plain eyebrow + large title, with the avatar as the shortcut into Settings.
    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(eyebrowText)
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(
                        LinearGradient(
                            colors: tokens.colors.eyebrowGradient,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                Text("Menu")
                    .font(tokens.typography.largeTitle)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(headerSummary)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .contentTransition(.numericText())
            }

            Spacer(minLength: 8)

            NavigationLink(value: MenuRoute.settings) {
                headerAvatar
            }
            .buttonStyle(GitHubPressStyle())
            .accessibilityLabel("Settings")
        }
        .padding(.top, 4)
    }

    /// Profile picture with the token gradient ring (same as Settings' profile hero).
    private var headerAvatar: some View {
        let ring = tokens.colors.eyebrowGradient
        let ringColors: [Color] = ring.isEmpty
            ? [tokens.colors.accent, tokens.colors.accent]
            : ring + [ring[0]]

        return Group {
            if let image = settingsStore.profileImage {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
            } else {
                ZStack {
                    Circle().fill(tokens.colors.accents.neutral.background)
                    Image(systemName: "person.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tokens.colors.accents.neutral.foreground)
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
        .contentShape(Circle())
        .padding(3)
        .background(
            Circle().strokeBorder(AngularGradient(colors: ringColors, center: .center), lineWidth: 2)
        )
    }

    // MARK: Search

    private var searchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(searchFocused ? tokens.colors.textPrimary : tokens.colors.textSecondary)

                TextField(
                    "",
                    text: $query,
                    prompt: Text("Search tools").foregroundColor(tokens.colors.textSecondary)
                )
                .font(.system(size: 15, weight: .regular))
                .foregroundColor(tokens.colors.textPrimary)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(openSingleResult)

                if !query.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { query = "" }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tokens.colors.groupBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(searchFocused ? tokens.colors.textSecondary.opacity(0.5) : tokens.colors.divider,
                                  lineWidth: searchFocused ? 1 : 0.5)
            )
            .animation(.snappy(duration: 0.2), value: searchFocused)
            .animation(.snappy(duration: 0.2), value: query.isEmpty)

            layoutToggle
        }
    }

    private var layoutToggle: some View {
        Button {
            withAnimation(.snappy(duration: 0.35)) {
                layoutRaw = (layout == .list ? MenuLayoutStyle.grid : .list).rawValue
            }
        } label: {
            Image(systemName: layout == .list ? "square.grid.2x2" : "list.bullet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(tokens.colors.groupBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(tokens.colors.divider, lineWidth: 0.5)
                )
        }
        .buttonStyle(GitHubPressStyle())
        .accessibilityLabel(layout == .list ? "Switch to grid" : "Switch to list")
    }

    /// Return on the keyboard jumps straight into the tool when the search
    /// has narrowed to exactly one.
    private func openSingleResult() {
        let results = searchResults
        guard results.count == 1, let only = results.first else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        open(only.id)
    }

    // MARK: Pinning

    private func togglePin(_ id: MenuRoute) {
        var ids = pinnedIDs
        if let existing = ids.firstIndex(of: id) {
            ids.remove(at: existing)
        } else {
            ids.append(id)
        }
        withAnimation(.snappy(duration: 0.35)) {
            pinnedRaw = ids.map(\.rawValue).joined(separator: ",")
        }
    }

    /// Moves a pinned tool left (-1) or right (+1) in Quick Access.
    private func movePin(_ id: MenuRoute, _ offset: Int) {
        var ids = pinnedIDs
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + offset) else { return }
        ids.swapAt(i, i + offset)
        withAnimation(.snappy(duration: 0.35)) {
            pinnedRaw = ids.map(\.rawValue).joined(separator: ",")
        }
    }

    // MARK: Empty State

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .light))
                .foregroundColor(tokens.colors.textSecondary)

            Text("No tools match “\(trimmedQuery)”")
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
                .multilineTextAlignment(.center)

            EdgeChip("Clear Search", icon: "xmark") {
                withAnimation(.snappy(duration: 0.2)) { query = "" }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .transition(.opacity)
    }

    // MARK: Version Footer

    /// Reads the version and build number from the app's Info.plist.
    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "Version \(version) (\(build))"
    }

    private var appDisplayName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? "App"
    }

    private var versionFooter: some View {
        VStack(spacing: 4) {
            Text(appDisplayName.uppercased())
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(2.5)
                .foregroundStyle(
                    LinearGradient(colors: tokens.colors.eyebrowGradient,
                                   startPoint: .leading, endPoint: .trailing)
                )
            Text(appVersionText)
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    // MARK: Destinations

    @ViewBuilder
    private func destination(for route: MenuRoute) -> some View {
        switch route {
        case .lyricsCorrector:
            LyricsCorrectorHostView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .tineyeSearch:
            ReverseImageSearchView(bottomInset: bottomInset)
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .ADM:
            DownloadManagerView(engine: downloadEngine ?? MultipartDownloadEngine(partCount: 4))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .rsChat:
            // RSChatLauncher presents RS Chat full-screen (own keyboard handling,
            // no floating tab bar over the input) and pops itself when closed.
            RSChatLauncher()
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .photoExport:
            // Uses a native nav bar (title + back button) to match the
            // Export Photos mock, unlike the other hidden-bar routes.
            PhotoExportView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

        case .videoManager:
            VideoManagerView(bottomInset: bottomInset)
                .ignoresSafeArea()
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .subDLTester:
            SubDLTesterView()
                .ignoresSafeArea()
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: bottomInset) }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .github:
            // Native nav bar (Back button), same as Settings. AnyView keeps this large screen's
            // view type out of the destination switch (stack size in Debug builds).
            AnyView(
                GitHubUploaderView()
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: bottomInset)
                    }
            )

        case .edgePush:
            // Cloudflare Worker KV push + admin (EdgePushView.swift). Native nav bar, same as GitHub.
            AnyView(
                EdgePushView()
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: bottomInset)
                    }
            )

        case .countdowns:
            // CountdownView owns its NavigationView (title, back chevron, menu), so
            // hide this stack's bar to avoid a double bar. Its chevron calls
            // dismiss(), which pops this route.
            CountdownView()
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .bookmarks:
            // Temporary links stashed from the share sheet (separate from the browser's bookmarks).
            BookmarksView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

        case .gemini:
            // GeminiChatLauncher covers the screen with the chat (own keyboard handling,
            // no floating tab bar over the composer) and pops itself when closed.
            GeminiChatLauncher()
                .toolbar(.hidden, for: .navigationBar)

        case .freeAI:
            // Same full-screen chat host as Gemini, backed by FreeAIEngine.
            FreeAIChatLauncher()
                .toolbar(.hidden, for: .navigationBar)

        case .cleaner:
            // Storage overview, junk cleanup and the 10 largest files (AppCleaner.swift).
            AppCleanerView(bottomInset: bottomInset)
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .screenMeter:
            ScreenMeterView(bottomInset: bottomInset)

        case .pcRemote:
            // The PC's screen inside Grim (PCRemote folder). Native nav bar.
            PCRemoteView(bottomInset: bottomInset)

        case .linkInspector:
            // Native large-title nav bar + system back/swipe-back, so the bar stays
            // visible and no enableSwipeBack() is needed. bottomInset feeds its dock.
            // Pass `onSendToDownloader:` to hand the final URL to ADM.
            LinkInspectorView(bottomInset: bottomInset)

        case .car:
            // Covers and songs for Bluetooth+ on the car's unit (CarLink.swift). Native nav bar.
            CarLinkView(bottomInset: bottomInset)

        case .apiManager:
            // Pads itself by streamBottomInset (set on this stack), so no extra inset here.
            APIManagerView()

        case .cloudflareWorkers:
            // Same layout as API Manager; pads itself by streamBottomInset.
            CFWorkersView()

        case .settings:
            // Native nav bar so the standard back button/title are visible.
            SettingsView(settingsStore: settingsStore)
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
        }
    }
}

// MARK: - Tool List (inside a card)

/// A group's tools as list rows (hairline separators) or 2-column tiles.
private struct MenuToolList: View {
    @Environment(\.menuTokens) private var tokens
    let rows: [MenuToolRow]
    let layout: MenuLayoutStyle
    let pinned: Set<MenuRoute>
    let tint: (MenuGroup) -> MenuAccentColors
    let onTogglePin: (MenuRoute) -> Void
    let onOpen: (MenuRoute) -> Void

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        switch layout {
        case .list:
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    NavigationLink(value: row.id) {
                        MenuToolRowView(row: row, tint: tint(row.group), isPinned: pinned.contains(row.id))
                    }
                    .buttonStyle(GitHubPressStyle())
                    .contextMenu { menu(for: row) }

                    if index < rows.count - 1 {
                        Rectangle().fill(tokens.colors.divider).frame(height: 0.5)
                            .padding(.leading, 44)
                    }
                }
            }
            .transition(.opacity)
        case .grid:
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(rows) { row in
                    NavigationLink(value: row.id) {
                        MenuToolTile(row: row, tint: tint(row.group), isPinned: pinned.contains(row.id))
                    }
                    .buttonStyle(GitHubPressStyle())
                    .contextMenu { menu(for: row) }
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func menu(for row: MenuToolRow) -> some View {
        let isPinned = pinned.contains(row.id)
        Button { onTogglePin(row.id) } label: {
            Label(isPinned ? "Unpin from Quick Access" : "Pin to Quick Access",
                  systemImage: isPinned ? "pin.slash" : "pin")
        }
        Button { onOpen(row.id) } label: {
            Label("Open", systemImage: "arrow.up.right.square")
        }
    }
}

// MARK: - Row (list layout)

private struct MenuToolRowView: View {
    @Environment(\.menuTokens) private var tokens
    let row: MenuToolRow
    let tint: MenuAccentColors
    let isPinned: Bool

    var body: some View {
        HStack(spacing: 12) {
            EdgeIconBadge(icon: row.icon, tint: tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(row.subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(tokens.colors.textSecondary)
                    .transition(.scale.combined(with: .opacity))
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .animation(.snappy(duration: 0.25), value: isPinned)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPinned ? "Pinned" : "")
    }
}

// MARK: - Tile (grid layout)

private struct MenuToolTile: View {
    @Environment(\.menuTokens) private var tokens
    let row: MenuToolRow
    let tint: MenuAccentColors
    let isPinned: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                EdgeIconBadge(icon: row.icon, tint: tint)
                Spacer(minLength: 0)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(tokens.colors.textSecondary)
                        .transition(.scale.combined(with: .opacity))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(row.subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .edgeWell(cornerRadius: 14)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.snappy(duration: 0.25), value: isPinned)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPinned ? "Pinned" : "")
    }
}

// MARK: - Quick Access

/// Pinned tools as a horizontal strip. Long-press a tile to move it or unpin it.
private struct MenuQuickAccessCard: View {
    @Environment(\.menuTokens) private var tokens
    let rows: [MenuToolRow]
    let collapsed: Binding<Bool>
    let tint: (MenuGroup) -> MenuAccentColors
    let onTogglePin: (MenuRoute) -> Void
    let onMove: (MenuRoute, Int) -> Void
    let onOpen: (MenuRoute) -> Void

    var body: some View {
        EdgeCard("Quick Access", icon: "pin", tint: tokens.colors.accents.amber,
                 subtitle: rows.isEmpty ? "Nothing pinned yet" : "\(rows.count) pinned",
                 collapsed: collapsed) {
            if rows.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 14, weight: .medium))
                    Text("Touch & hold any tool to pin it here")
                        .font(tokens.typography.subtitle)
                    Spacer(minLength: 0)
                }
                .foregroundColor(tokens.colors.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tokens.colors.divider, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                )
            } else {
                // Bleeds to the card's edges so tiles scroll under its padding.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            NavigationLink(value: row.id) { tile(row) }
                                .buttonStyle(GitHubPressStyle())
                                .contextMenu { menu(for: row, index: index) }
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, tokens.spacing.cardPadding)
                }
                .padding(.horizontal, -tokens.spacing.cardPadding)
            }
        }
    }

    private func tile(_ row: MenuToolRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EdgeIconBadge(icon: row.icon, tint: tint(row.group))
            Text(row.title)
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 112, alignment: .leading)
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .edgeWell(cornerRadius: 14)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func menu(for row: MenuToolRow, index: Int) -> some View {
        Button { onOpen(row.id) } label: { Label("Open", systemImage: "arrow.up.right.square") }
        if index > 0 {
            Button { onMove(row.id, -1) } label: { Label("Move Left", systemImage: "arrow.left") }
        }
        if index < rows.count - 1 {
            Button { onMove(row.id, 1) } label: { Label("Move Right", systemImage: "arrow.right") }
        }
        Divider()
        Button(role: .destructive) { onTogglePin(row.id) } label: {
            Label("Unpin", systemImage: "pin.slash")
        }
    }
}
