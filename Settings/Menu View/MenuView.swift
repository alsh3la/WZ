//
//  MenuView.swift
//  Grim
//
//  Menu tab: entry point for app tools & settings.
//
//  Redesign
//  • Glowing header: greeting, big title, stat chips, ringed avatar
//  • Search bar + list/grid toggle share one row
//  • Quick Access "dock": long-press any tool to pin / unpin it
//  • Tools grouped into shelves (Assistants, Media, Connect & Transfer,
//    Utilities), each collapsible; Assistants are large feature cards
//  • Settings as a profile card at the bottom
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

// MARK: - Categories & Row Model

/// Tools are grouped so the screen reads as a few labelled shelves instead of one long list.
private enum MenuCategory: String, CaseIterable, Identifiable {
    case assistants, media, network, utilities

    var id: String { rawValue }

    var title: String {
        switch self {
        case .assistants: return "Assistants"
        case .media:      return "Media"
        case .network:    return "Connect & Transfer"
        case .utilities:  return "Utilities"
        }
    }

    var icon: String {
        switch self {
        case .assistants: return "sparkles"
        case .media:      return "play.fill"
        case .network:    return "antenna.radiowaves.left.and.right"
        case .utilities:  return "wrench.and.screwdriver.fill"
        }
    }

    var accent: KeyPath<MenuAccentPalette, MenuAccentColors> {
        switch self {
        case .assistants: return \.blue
        case .media:      return \.coral
        case .network:    return \.teal
        case .utilities:  return \.amber
        }
    }

    /// Featured shelves render as large gradient cards (in both list and grid layouts).
    var isFeatured: Bool { self == .assistants }
}

/// One tool row's static content. Kept as data (rather than one bespoke
/// view per row) so list, grid, featured and Quick Access all render from one source.
private struct MenuToolRow: Identifiable {
    let id: MenuRoute
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
    var category: MenuCategory = .utilities
}

private enum MenuLayoutStyle: String {
    case list
    case grid
}

// MARK: - Shared Badge

/// Gradient icon badge with a soft glow, used by every row / tile / card.
private struct MenuBadge: View {
    let icon: String
    let colors: MenuAccentColors
    var size: CGFloat = 36
    var iconSize: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        ZStack {
            shape.fill(
                LinearGradient(colors: [colors.background, colors.background.opacity(0.55)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            shape.strokeBorder(colors.foreground.opacity(0.22), lineWidth: 0.8)
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(colors.foreground)
        }
        .frame(width: size, height: size)
        .shadow(color: colors.foreground.opacity(0.18), radius: 6, y: 2)
    }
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

    @AppStorage("Menu.layout") private var layoutRaw = MenuLayoutStyle.list.rawValue
    /// Comma-separated `MenuRoute` raw values, in the order they were pinned.
    @AppStorage("Menu.pinned") private var pinnedRaw = ""
    /// Comma-separated `MenuCategory` raw values that are collapsed.
    @AppStorage("Menu.collapsedCategories") private var collapsedRaw = ""

    @State private var query = ""
    @State private var appeared = false
    @FocusState private var searchFocused: Bool

    private let toolRows: [MenuToolRow] = [
        .init(id: .gemini, icon: "sparkles", title: "Gemini",
              subtitle: "AI assistant with your documents", accent: \.blue, category: .assistants),
        .init(id: .freeAI, icon: "bolt.circle", title: "Free.ai",
              subtitle: "Free AI chat · 575 models", accent: \.teal, category: .assistants),

        .init(id: .lyricsCorrector, icon: "waveform", title: "Lyrics Timestamp Corrector",
              subtitle: "Upload & correct synced lyrics", accent: \.purple, category: .media),
        .init(id: .subDLTester, icon: "captions.bubble", title: "Subtitles",
              subtitle: "Search & download via SubDL", accent: \.teal, category: .media),
        .init(id: .videoManager, icon: "play.rectangle.on.rectangle", title: "Video Cleaner",
              subtitle: "Clean Local Videos", accent: \.amber, category: .media),
        .init(id: .photoExport, icon: "photo.on.rectangle.angled", title: "Export Photos",
              subtitle: "Back up your library to a ZIP", accent: \.coral, category: .media),

        .init(id: .ADM, icon: "arrow.down.circle", title: "ADM",
              subtitle: "Advanced download manager", accent: \.blue, category: .network),
        .init(id: .rsChat, icon: "bubble.left.and.bubble.right", title: "RS Chat",
              subtitle: "Local-network chat & file sharing", accent: \.teal, category: .network),

        .init(id: .tineyeSearch, icon: "arrow.2.squarepath", title: "Reverse Search",
              subtitle: "Reverse image search with save", accent: \.teal, category: .utilities),
        .init(id: .github, icon: "arrow.up.to.line", title: "RS GitHub",
              subtitle: "Releases, clones & update Gist", accent: \.purple, category: .utilities),
        .init(id: .countdowns, icon: "timer", title: "Countdowns",
              subtitle: "Live timers & calendar import", accent: \.pink, category: .utilities),
        .init(id: .bookmarks, icon: "bookmark", title: "Bookmarks",
              subtitle: "Temporary links from the share sheet", accent: \.amber, category: .utilities),
    ]

    private let generalRows: [MenuToolRow] = [
        .init(id: .settings, icon: "gearshape", title: "Settings",
              subtitle: "Profile, theme, sync & backup", accent: \.neutral),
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

    private func toolsIn(_ category: MenuCategory) -> [MenuToolRow] {
        toolRows.filter { $0.category == category && matches($0) }
    }

    private var visibleCategories: [MenuCategory] {
        MenuCategory.allCases.filter { !toolsIn($0).isEmpty }
    }

    private var collapsedSet: Set<String> {
        Set(collapsedRaw.split(separator: ",").map(String.init))
    }

    /// Searching always expands, so matches are never hidden.
    private func isCollapsed(_ category: MenuCategory) -> Bool {
        collapsedSet.contains(category.rawValue) && !isSearching
    }

    private func toggleCollapsed(_ category: MenuCategory) {
        var set = collapsedSet
        if set.contains(category.rawValue) { set.remove(category.rawValue) } else { set.insert(category.rawValue) }
        collapsedRaw = set.sorted().joined(separator: ",")
    }

    private var accent: Color { accentManager.current.accent }

    // MARK: Body

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    header

                    HStack(spacing: 10) {
                        searchField
                        layoutToggle
                    }

                    if !isSearching {
                        quickAccessSection
                    }

                    if isSearching && filteredTools.isEmpty && filteredGeneral.isEmpty {
                        emptyState
                    }

                    ForEach(Array(visibleCategories.enumerated()), id: \.element.id) { offset, category in
                        categorySection(category, order: offset)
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

    /// Greeting eyebrow + big "Menu" title + quick stats, with a soft accent glow
    /// behind the profile avatar (the shortcut into Settings).
    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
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

                HStack(spacing: 6) {
                    statChip(icon: "square.grid.2x2.fill", text: "\(toolRows.count) tools")
                    if !pinnedRows.isEmpty {
                        statChip(icon: "pin.fill", text: "\(pinnedRows.count) pinned")
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }

            Spacer(minLength: 8)

            NavigationLink(value: MenuRoute.settings) {
                headerAvatar
            }
            .buttonStyle(MenuScaleButtonStyle(scale: 0.9))
        }
        .padding(.top, 4)
        .background(alignment: .topTrailing) {
            RadialGradient(
                colors: [accent.opacity(0.30), accent.opacity(0)],
                center: .center,
                startRadius: 2,
                endRadius: 150
            )
            .frame(width: 300, height: 300)
            .offset(x: 70, y: -90)
            .allowsHitTesting(false)
        }
    }

    private func statChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
        .foregroundColor(accentManager.current.soft)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(accent.opacity(0.14)))
        .overlay(Capsule().strokeBorder(accent.opacity(0.28), lineWidth: 0.5))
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
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
        .padding(3)
        .background(
            Circle().strokeBorder(AngularGradient(colors: ringColors, center: .center), lineWidth: 2.5)
        )
        .shadow(color: accent.opacity(0.35), radius: 12, y: 4)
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
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .fill(.ultraThinMaterial)
        )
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

    private var layoutToggle: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                layoutRaw = (layout == .list ? MenuLayoutStyle.grid : .list).rawValue
            }
        } label: {
            Image(systemName: layout == .list ? "square.grid.2x2.fill" : "list.bullet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(accent)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                        .fill(accent.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                        .strokeBorder(accent.opacity(0.3), lineWidth: 0.5)
                )
        }
        .buttonStyle(MenuScaleButtonStyle(scale: 0.9))
        .accessibilityLabel(layout == .list ? "Switch to grid" : "Switch to list")
    }

    // MARK: Quick Access

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel(icon: "pin.fill", title: "Quick Access", colors: nil)

            if pinnedRows.isEmpty {
                pinHint
            } else {
                // Bleeds to the screen edges so the dock scrolls under the margins.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(pinnedRows) { row in
                            pinnedCard(row)
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, tokens.spacing.horizontalPadding)
                    .padding(.vertical, 4)
                }
                .padding(.horizontal, -tokens.spacing.horizontalPadding)
            }
        }
    }

    private func sectionLabel(icon: String, title: String, colors: MenuAccentColors?) -> some View {
        HStack(spacing: 8) {
            if let colors {
                MenuBadge(icon: icon, colors: colors, size: 22, iconSize: 10)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(accent)
            }
            Text(title)
                .font(tokens.typography.sectionHeader)
                .foregroundColor(tokens.colors.textSecondary)
                .textCase(.uppercase)
                .tracking(0.4)
        }
        .padding(.horizontal, 4)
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

    /// Dock-style pinned tile: big glowing icon, label underneath.
    private func pinnedCard(_ row: MenuToolRow) -> some View {
        let colors = tokens.colors.accents[keyPath: row.accent]
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        return NavigationLink(value: row.id) {
            VStack(spacing: 8) {
                MenuBadge(icon: row.icon, colors: colors, size: 50, iconSize: 22)

                Text(row.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: 80)
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .background(shape.fill(tokens.colors.groupBackground))
            .overlay(shape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(MenuScaleButtonStyle())
        .contextMenu { pinMenu(for: row) }
    }

    // MARK: Category Shelves

    private func categorySection(_ category: MenuCategory, order: Int) -> some View {
        let rows = toolsIn(category)
        let collapsed = isCollapsed(category)

        return VStack(alignment: .leading, spacing: 10) {
            categoryHeader(category, count: rows.count, collapsed: collapsed)

            if !collapsed {
                categoryContent(category, rows: rows, order: order)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func categoryHeader(_ category: MenuCategory, count: Int, collapsed: Bool) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                toggleCollapsed(category)
            }
        } label: {
            HStack(spacing: 8) {
                sectionLabel(icon: category.icon, title: category.title,
                             colors: tokens.colors.accents[keyPath: category.accent])

                Text("\(count)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.colors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tokens.colors.groupBackground))

                Spacer(minLength: 0)

                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(tokens.colors.textSecondary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .padding(.trailing, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func categoryContent(_ category: MenuCategory, rows: [MenuToolRow], order: Int) -> some View {
        if category.isFeatured {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    featureTile(row, index: index + order)
                }
            }
        } else if layout == .grid {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    gridTile(row, index: index + order)
                }
            }
        } else {
            MenuGroupedSection {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    listRow(row, index: index + order)
                    if index < rows.count - 1 {
                        MenuRowDivider()
                    }
                }
            }
        }
    }

    // MARK: General (Settings) Card

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel(icon: "gearshape.fill", title: "General",
                         colors: tokens.colors.accents.neutral)

            ForEach(Array(filteredGeneral.enumerated()), id: \.element.id) { index, row in
                settingsCard(row, index: index)
            }
        }
    }

    private func settingsCard(_ row: MenuToolRow, index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: tokens.radii.group + 4, style: .continuous)

        return staggered(
            NavigationLink(value: row.id) {
                HStack(spacing: 14) {
                    Group {
                        if let image = settingsStore.profileImage {
                            Color.clear.overlay {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .allowsHitTesting(false)
                            }
                        } else {
                            ZStack {
                                Circle().fill(tokens.colors.accents.neutral.background)
                                Image(systemName: row.icon)
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundColor(tokens.colors.accents.neutral.foreground)
                            }
                        }
                    }
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                        Text(row.subtitle)
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if pinnedIDs.contains(row.id) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(accent)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.colors.chevron)
                }
                .padding(14)
                .background(
                    shape.fill(
                        LinearGradient(
                            colors: [accent.opacity(0.14), tokens.colors.groupBackground],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                )
                .overlay(shape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
                .contentShape(shape)
            }
            .buttonStyle(MenuScaleButtonStyle(scale: 0.98))
            .contextMenu { pinMenu(for: row) },
            index: index + visibleCategories.count
        )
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

    private func featureTile(_ row: MenuToolRow, index: Int) -> some View {
        staggered(
            NavigationLink(value: row.id) {
                MenuFeatureTile(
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
            MenuBadge(icon: icon, colors: accentColors, size: 34, iconSize: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)

                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(1)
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
        let shape = RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                MenuBadge(icon: icon, colors: colors, size: 38, iconSize: 17)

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
            shape.fill(
                LinearGradient(
                    colors: [colors.background.opacity(0.4), tokens.colors.groupBackground],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        )
        .overlay(shape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        .contentShape(shape)
    }
}

// MARK: - Feature Tile (large gradient card)

private struct MenuFeatureTile: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
    var isPinned: Bool = false
    var pinTint: Color = .accentColor

    var body: some View {
        let colors = tokens.colors.accents[keyPath: accent]
        let shape = RoundedRectangle(cornerRadius: tokens.radii.group + 6, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                MenuBadge(icon: icon, colors: colors, size: 44, iconSize: 20)

                Spacer(minLength: 0)

                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(pinTint)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(colors.foreground.opacity(0.8))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(colors.foreground.opacity(0.14)))
                }
            }

            Spacer(minLength: 18)

            Text(title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1)

            Text(subtitle)
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background {
            ZStack(alignment: .topTrailing) {
                shape.fill(
                    LinearGradient(
                        colors: [colors.background, tokens.colors.groupBackground],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                Image(systemName: icon)
                    .font(.system(size: 92, weight: .bold))
                    .foregroundColor(colors.foreground.opacity(0.07))
                    .rotationEffect(.degrees(-12))
                    .offset(x: 22, y: 34)
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(colors.foreground.opacity(0.2), lineWidth: 0.6))
        .contentShape(shape)
    }
}
