//
//  MenuView.swift
//  Grim
//
//  Menu tab: entry point for app tools & settings.
//
//  Redesign highlights
//  • Time-aware greeting header with an accent-ringed avatar
//  • Live search (Return opens the result when only one matches)
//  • Quick Access strip: long-press any tool to pin / unpin it
//  • List ⇄ Grid layout toggle (remembered)
//  • Staggered reveal, spring press feedback, haptics
//  • Follows the Accent Theme chosen in Settings (AccentTheme.swift)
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
    case settings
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

// MARK: - Press Style

/// Spring scale-down used on cards, tiles and the avatar.
private struct MenuScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Row Model

/// One tool row's static content. Kept as data (rather than one bespoke
/// view per row) so list, grid and Quick Access all render from one source.
private struct MenuToolRow: Identifiable {
    let id: MenuRoute
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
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

    @AppStorage("Menu.toolsCollapsed") private var toolsCollapsed = false
    @AppStorage("Menu.generalCollapsed") private var generalCollapsed = false
    @AppStorage("Menu.layout") private var layoutRaw = MenuLayoutStyle.list.rawValue
    /// Comma-separated `MenuRoute` raw values, in the order they were pinned.
    @AppStorage("Menu.pinned") private var pinnedRaw = ""

    @State private var query = ""
    @State private var appeared = false
    @FocusState private var searchFocused: Bool

    private let toolRows: [MenuToolRow] = [
        .init(id: .gemini, icon: "sparkles", title: "Gemini",
              subtitle: "AI assistant with your documents", accent: \.blue),
        .init(id: .freeAI, icon: "bolt.circle", title: "Free.ai",
              subtitle: "Free AI chat · 575 models", accent: \.teal),
        .init(id: .lyricsCorrector, icon: "waveform", title: "Lyrics Timestamp Corrector",
              subtitle: "Upload & correct synced lyrics", accent: \.purple),
        .init(id: .tineyeSearch, icon: "arrow.2.squarepath", title: "Reverse Search",
              subtitle: "Reverse image search with save", accent: \.teal),
        .init(id: .ADM, icon: "arrow.down.circle", title: "ADM",
              subtitle: "Advanced download manager", accent: \.blue),
        .init(id: .rsChat, icon: "bubble.left.and.bubble.right", title: "RS Chat",
              subtitle: "Local-network chat & file sharing", accent: \.teal),
        .init(id: .photoExport, icon: "photo.on.rectangle.angled", title: "Export Photos",
              subtitle: "Back up your library to a ZIP", accent: \.coral),
        .init(id: .videoManager, icon: "play.rectangle.on.rectangle", title: "Video Cleaner",
              subtitle: "Clean Local Videos", accent: \.amber),
        .init(id: .subDLTester, icon: "captions.bubble", title: "Subtitles",
              subtitle: "Search & download via SubDL", accent: \.teal),
        .init(id: .github, icon: "arrow.up.to.line", title: "RS GitHub",
              subtitle: "Releases, clones & update Gist", accent: \.purple),
        .init(id: .countdowns, icon: "timer", title: "Countdowns",
              subtitle: "Live timers & calendar import", accent: \.pink),
        .init(id: .bookmarks, icon: "bookmark", title: "Bookmarks",
              subtitle: "Temporary links from the share sheet", accent: \.amber),
    ]

    private let generalRows: [MenuToolRow] = [
        .init(id: .settings, icon: "gearshape", title: "Settings",
              subtitle: "Profile picture & background", accent: \.neutral),
    ]

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    // MARK: Derived State

    private var layout: MenuLayoutStyle { MenuLayoutStyle(rawValue: layoutRaw) ?? .list }

    private var allRows: [MenuToolRow] { toolRows + generalRows }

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

    private func matches(_ row: MenuToolRow) -> Bool {
        guard isSearching else { return true }
        return row.title.localizedCaseInsensitiveContains(trimmedQuery)
            || row.subtitle.localizedCaseInsensitiveContains(trimmedQuery)
    }

    private var filteredTools: [MenuToolRow] { toolRows.filter(matches) }
    private var filteredGeneral: [MenuToolRow] { generalRows.filter(matches) }

    private var accent: Color { accentManager.current.accent }

    // MARK: Body

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    header
                    searchField

                    if !isSearching {
                        quickAccessSection
                    }

                    if isSearching && filteredTools.isEmpty && filteredGeneral.isEmpty {
                        emptyState
                    }

                    if !filteredTools.isEmpty {
                        toolsSection
                    }

                    if !filteredGeneral.isEmpty {
                        generalSection
                    }
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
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
            .menuScreenBackground(image: settingsStore.backgroundImage)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MenuRoute.self) { route in
                destination(for: route)
            }
            .onAppear { appeared = true }
        }
        // Pushed screens (Drive Sync, etc.) inherit the measured tab bar height,
        // so their last rows scroll clear of the floating tab bar.
        .environment(\.streamBottomInset, bottomInset)
        .menuTokens(tokens)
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
        let tools = "\(toolRows.count) tools"
        let pinned = pinnedRows.count
        return pinned > 0 ? "\(tools) · \(pinned) pinned" : tools
    }

    /// Greeting eyebrow + big "Menu" title, with the profile avatar as the
    /// shortcut into Settings.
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
                            colors: accentManager.current.gradient,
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
            .buttonStyle(MenuScaleButtonStyle(scale: 0.9))
        }
        .padding(.top, 4)
    }

    private var headerAvatar: some View {
        let ringColors = accentManager.current.gradient + [accentManager.current.gradient.first ?? accent]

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
                    Circle().fill(tokens.colors.groupBackground)
                    Image(systemName: "person.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
        .padding(3)
        .background(
            Circle().strokeBorder(AngularGradient(colors: ringColors, center: .center), lineWidth: 2)
        )
        .contentShape(Circle())
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(searchFocused ? accent : tokens.colors.textSecondary)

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
                    withAnimation(.easeOut(duration: 0.18)) { query = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .fill(tokens.colors.groupBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(searchFocused ? accent.opacity(0.75) : tokens.colors.divider,
                              lineWidth: searchFocused ? 1 : 0.5)
        )
        .animation(.easeOut(duration: 0.18), value: searchFocused)
        .animation(.easeOut(duration: 0.18), value: query.isEmpty)
    }

    /// Return on the keyboard jumps straight into the tool when the search
    /// has narrowed to exactly one.
    private func openSingleResult() {
        let results = filteredTools + filteredGeneral
        guard results.count == 1, let only = results.first else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        searchFocused = false
        path.append(only.id)
    }

    // MARK: Quick Access

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(accent)
                Text("Quick Access")
                    .font(tokens.typography.sectionHeader)
                    .foregroundColor(tokens.colors.textSecondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
            }
            .padding(.horizontal, 4)

            if pinnedRows.isEmpty {
                pinHint
            } else {
                // Bleeds to the screen edges so the strip scrolls under the margins.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(pinnedRows) { row in
                            pinnedCard(row)
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, tokens.spacing.horizontalPadding)
                }
                .padding(.horizontal, -tokens.spacing.horizontalPadding)
            }
        }
    }

    private var pinHint: some View {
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
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(tokens.colors.divider,
                              style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
    }

    private func pinnedCard(_ row: MenuToolRow) -> some View {
        let colors = tokens.colors.accents[keyPath: row.accent]

        return NavigationLink(value: row.id) {
            VStack(alignment: .leading, spacing: 10) {
                badge(icon: row.icon, colors: colors, size: 38, iconSize: 17)

                Text(row.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 118, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [colors.background.opacity(0.55), tokens.colors.groupBackground],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .strokeBorder(tokens.colors.divider, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
        }
        .buttonStyle(MenuScaleButtonStyle())
        .contextMenu { pinMenu(for: row) }
    }

    // MARK: Tools Section

    private var toolsSection: some View {
        collapsibleSection(
            "Tools",
            count: filteredTools.count,
            collapsed: $toolsCollapsed
        ) {
            layoutToggle
        } content: {
            switch layout {
            case .list:
                MenuGroupedSection {
                    ForEach(Array(filteredTools.enumerated()), id: \.element.id) { index, row in
                        listRow(row, index: index)
                        if index < filteredTools.count - 1 {
                            MenuRowDivider()
                        }
                    }
                }
            case .grid:
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(Array(filteredTools.enumerated()), id: \.element.id) { index, row in
                        gridTile(row, index: index)
                    }
                }
            }
        }
    }

    private var layoutToggle: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                layoutRaw = (layout == .list ? MenuLayoutStyle.grid : .list).rawValue
            }
        } label: {
            Image(systemName: layout == .list ? "square.grid.2x2.fill" : "list.bullet")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
                .frame(width: 30, height: 26)
                .background(Capsule().fill(accent.opacity(0.15)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(MenuScaleButtonStyle(scale: 0.88))
        .accessibilityLabel(layout == .list ? "Switch to grid" : "Switch to list")
    }

    // MARK: General Section

    private var generalSection: some View {
        collapsibleSection(
            "General",
            count: filteredGeneral.count,
            collapsed: $generalCollapsed
        ) {
            EmptyView()
        } content: {
            MenuGroupedSection {
                ForEach(Array(filteredGeneral.enumerated()), id: \.element.id) { index, row in
                    listRow(row, index: index)
                    if index < filteredGeneral.count - 1 {
                        MenuRowDivider()
                    }
                }
            }
        }
    }

    // MARK: Collapsible Section

    private func collapsibleSection<Accessory: View, Content: View>(
        _ title: String,
        count: Int,
        collapsed: Binding<Bool>,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) -> some View {
        // Searching always expands, so matches are never hidden.
        let isCollapsed = collapsed.wrappedValue && !isSearching

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        collapsed.wrappedValue.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(tokens.typography.sectionHeader)
                            .foregroundColor(tokens.colors.textSecondary)
                            .textCase(.uppercase)
                            .tracking(0.4)

                        Text("\(count)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundColor(tokens.colors.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(tokens.colors.groupBackground))

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(tokens.colors.textSecondary)
                            .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                accessory()
            }
            .padding(.horizontal, 4)

            if !isCollapsed {
                content()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: Row / Tile Builders

    private func staggered<V: View>(_ view: V, index: Int) -> some View {
        view
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 12)
            .animation(
                .spring(response: 0.5, dampingFraction: 0.86).delay(Double(index) * 0.035),
                value: appeared
            )
    }

    private func listRow(_ row: MenuToolRow, index: Int) -> some View {
        staggered(
            NavigationLink(value: row.id) {
                MenuRow(
                    icon: row.icon,
                    title: row.title,
                    subtitle: row.subtitle,
                    accent: row.accent,
                    isPinned: pinnedIDs.contains(row.id),
                    pinTint: accent
                )
            }
            .buttonStyle(PressableRowStyle())
            .contextMenu { pinMenu(for: row) },
            index: index
        )
    }

    private func gridTile(_ row: MenuToolRow, index: Int) -> some View {
        staggered(
            NavigationLink(value: row.id) {
                MenuTile(
                    icon: row.icon,
                    title: row.title,
                    subtitle: row.subtitle,
                    accent: row.accent,
                    isPinned: pinnedIDs.contains(row.id),
                    pinTint: accent
                )
            }
            .buttonStyle(MenuScaleButtonStyle())
            .contextMenu { pinMenu(for: row) },
            index: index
        )
    }

    private func badge(icon: String, colors: MenuAccentColors, size: CGFloat, iconSize: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: tokens.radii.iconBadge + 2, style: .continuous)
                .fill(colors.background)
                .frame(width: size, height: size)
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundColor(colors.foreground)
        }
    }

    // MARK: Pinning

    @ViewBuilder
    private func pinMenu(for row: MenuToolRow) -> some View {
        let pinned = pinnedIDs.contains(row.id)
        Button {
            togglePin(row.id)
        } label: {
            Label(pinned ? "Unpin from Quick Access" : "Pin to Quick Access",
                  systemImage: pinned ? "pin.slash" : "pin")
        }
        Button {
            path.append(row.id)
        } label: {
            Label("Open", systemImage: "arrow.up.right.square")
        }
    }

    private func togglePin(_ id: MenuRoute) {
        var ids = pinnedIDs
        if let existing = ids.firstIndex(of: id) {
            ids.remove(at: existing)
        } else {
            ids.append(id)
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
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

            Button {
                withAnimation(.easeOut(duration: 0.18)) { query = "" }
            } label: {
                Text("Clear Search")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(MenuScaleButtonStyle(scale: 0.92))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .transition(.opacity)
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
            // Native nav bar (Back button), same as Settings.
            GitHubUploaderView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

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

        case .settings:
            // Native nav bar so the standard back button/title are visible.
            SettingsView(settingsStore: settingsStore)
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
        }
    }
}

// MARK: - Menu Row (list layout)

private struct MenuRow: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
    var isPinned: Bool = false
    var pinTint: Color = .accentColor

    var body: some View {
        let accentColors = tokens.colors.accents[keyPath: accent]

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(accentColors.background)
                    .frame(width: 32, height: 32)

                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(accentColors.foreground)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)

                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
            }

            Spacer()

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(pinTint)
                    .transition(.scale.combined(with: .opacity))
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

// MARK: - Menu Tile (grid layout)

private struct MenuTile: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
    var isPinned: Bool = false
    var pinTint: Color = .accentColor

    var body: some View {
        let colors = tokens.colors.accents[keyPath: accent]

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                ZStack {
                    RoundedRectangle(cornerRadius: tokens.radii.iconBadge + 2, style: .continuous)
                        .fill(colors.background)
                        .frame(width: 38, height: 38)
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(colors.foreground)
                }

                Spacer(minLength: 0)

                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(pinTint)
                        .transition(.scale.combined(with: .opacity))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [colors.background.opacity(0.4), tokens.colors.groupBackground],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(tokens.colors.divider, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
    }
}
