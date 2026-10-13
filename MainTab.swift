//
//  MainAppView.swift
//  Main app screen: Inbox title bar + custom 5-icon tab bar with raised "+" button.
//

import SwiftUI

// MARK: - Tab Definition

enum TabPage {
    case primary, secondary

    var toggled: TabPage { self == .primary ? .secondary : .primary }

    /// Slot order: [left1, left2, right1, right2] (swap button sits in the middle).
    var tabs: [MainTab] {
        switch self {
        case .primary:   return [.inbox, .perks, .folder, .menu]
        case .secondary: return [.browser, .tvShows, .music, .more]
        }
    }
}

enum MainTab: Int, CaseIterable {
    // Page 1
    case inbox
    case perks
    case folder
    case menu
    // Page 2
    case browser
    case tvShows
    case music
    case more

    var page: TabPage {
        switch self {
        case .inbox, .perks, .folder, .menu: return .primary
        case .browser, .tvShows, .music, .more: return .secondary
        }
    }

    var systemImage: String {
        switch self {
        case .inbox:    return "tray.fill"
        case .perks:    return "shield.lefthalf.filled"
        case .folder:   return "folder.fill"
        case .menu:     return "line.horizontal.3"
        case .browser:  return "safari.fill"
        case .tvShows:  return "play.rectangle.fill"
        case .music:    return "music.note"
        case .more:     return "square.dashed"
        }
    }

    var label: String {
        switch self {
        case .inbox:    return "Inbox"
        case .perks:    return "Perks"
        case .folder:   return "Library"
        case .menu:     return "Menu"
        case .browser:  return "Browser"
        case .tvShows:  return "Watch"
        case .music:    return "Music"
        case .more:     return "More"
        }
    }
}

// MARK: - Placeholder (swap in your real views)

private struct TabPlaceholderView: View {
    let eyebrow: String
    let title: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LibraryHeader(eyebrow: eyebrow, title: title)
                .padding(.horizontal, 20)
                .padding(.top, 60)
            Spacer()
            VStack(spacing: 12) {
                LibraryIconTile(symbol: symbol, side: 64)
                Text("Nothing here yet")
                    .font(.subheadline)
                    .foregroundColor(LibraryTheme.secondary)
            }
            .frame(maxWidth: .infinity)
            Spacer()
            Spacer()
        }
        .libraryBackground()
    }
}

// MARK: - Tab Bar Height Measurement

/// Nested NavigationStacks (like the one inside WarzoneResurgenceMetaView) don't
/// reliably inherit an ancestor's `.safeAreaInset` reservation, so instead of
/// hoping that propagates, we measure the tab bar's actual rendered height here
/// and hand it directly to any tab content that needs to reserve scroll space for it.
private struct TabBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Press Feedback

/// Tactile scale-down while held, spring back on release — applied to every
/// button in the tab bar so taps feel responsive, not just decorative.
private struct TabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Main App View

struct MainAppView: View {
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @State private var selectedTab: MainTab = .inbox
    @State private var tabBarHeight: CGFloat = 100 // sensible fallback until measured
    @StateObject private var downloadEngine = MultipartDownloadEngine(partCount: 4) // one shared engine for the Browser tab
    @State private var browserLoaded = false  // browser is created on first visit, then kept alive
    @State private var swapPulse: Bool = false
    @State private var suppressNextTap = false  // swallows the tap that follows a Browser long-press
    @State private var page: TabPage = .primary
    @State private var lastPrimary: MainTab = .inbox      // remembered tab per page
    @State private var lastSecondary: MainTab = .browser
    @State private var menuPath = NavigationPath() // lets re-tapping the Menu icon pop back to MenuView's root
    @State private var folderPath = NavigationPath() // re-tapping Library pops to the Documents root
    @State private var perksPath = NavigationPath() // lets re-tapping the Perks icon pop back to GameHubView's choice screen
    @Namespace private var tabHighlight // drives the sliding selection pill between icons

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case .inbox:
                        // Central index: exported LRC files, internal notifications, updates
                        InboxView()

                    case .perks:
                        // Choice screen between Perks tier list and Warzone meta
                        // (from PerkPackage.swift / WeaponCategory.swift)
                        GameHubView(
                            path: $perksPath,
                            bottomInset: tabBarHeight,
                            backgroundImage: settingsStore.backgroundImage
                        )

                    case .menu:
                        // Menu: list of tools, e.g. Lyrics Timestamp Corrector (Upload + Player flow)
                        MenuView(path: $menuPath, bottomInset: tabBarHeight, downloadEngine: downloadEngine)

                    case .folder:
                        // Library: Documents browser + mini terminal (FileManager.swift)
                        LibraryView(path: $folderPath, bottomInset: tabBarHeight)

                    case .browser:
                        // Rendered by `browserLayer` below (kept alive across tab switches)
                        Color.clear

                    case .tvShows:
                        // TV library: pick a Documents folder, list MP4s by folder/episode name (TVShowsView.swift)
                        // Movies | TV Shows switcher + the Add Folder flow (Movie / TV Show choice)
                        MediaLibraryView()

                    case .music:
                        // Library of audio files in Documents + player (MusicPlayer.swift)
                        MusicView(bottomInset: 0) // tab bar space already reserved by MainAppView's safeAreaInset

                    case .more:
                        // Intentionally empty for now
                        TabPlaceholderView(eyebrow: "Coming Soon", title: "Empty", symbol: "square.dashed")
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: selectedTab)

            if browserLoaded || selectedTab == .browser {
                browserLayer
            }
        }
        .onChange(of: selectedTab) { _, new in
            if new == .browser { browserLoaded = true }
        }
        .task {
            // Resolved once, up front, so it's already answered by the
            // time a background meta-alert scan needs to know whether it
            // can push a local notification.
            await LoadoutChangeMonitor.shared.requestNotificationPermissionIfNeeded()
        }
        .safeAreaInset(edge: .bottom) {
            customTabBar
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: TabBarHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .onPreferenceChange(TabBarHeightKey.self) { height in
            if height > 0 { tabBarHeight = height }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Browser (persistent)

    /// Lives in the ZStack permanently once opened, so pages, tabs and scroll
    /// position survive switching to other tabs. Hidden + non-interactive
    /// when another tab is selected.
    private var browserLayer: some View {
        let active = selectedTab == .browser
        return BrowserDownloadView(engine: downloadEngine, onExit: {
            // ✕ in the address bar: back to page 1 (last used tab)
            if page == .secondary { swapPage() }
        })
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
        .animation(.easeInOut(duration: 0.18), value: selectedTab)
    }

    // MARK: Custom Tab Bar

    private var customTabBar: some View {
        HStack(spacing: 2) {
            slot(0)
            slot(1)
            swapButton
            slot(2)
            slot(3)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                .overlay(
                    Capsule()
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.45), radius: 18, y: 8)
        )
        // Floating: inset from the screen edges, and *not* ignoring the
        // bottom safe area — so the pill sits with a visible gap above the
        // home indicator instead of a bar flush against the bottom edge.
        .padding(.horizontal, 26)
        .padding(.bottom, 10)
    }

    private func tabButton(_ tab: MainTab) -> some View {
        let isSelected = selectedTab == tab

        return Button {
            if tab == .browser && suppressNextTap { suppressNextTap = false; return }
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()

            if isSelected {
                switch tab {
                case .menu:
                    // Already on Menu: pop any pushed tool back to the Menu root.
                    if !menuPath.isEmpty {
                        menuPath.removeLast(menuPath.count)
                    }
                case .folder:
                    if !folderPath.isEmpty {
                        folderPath.removeLast(folderPath.count)
                    }
                case .perks:
                    // Already on Perks: pop back to the Perks/Warzone choice screen.
                    if !perksPath.isEmpty {
                        perksPath.removeLast(perksPath.count)
                    }
                default:
                    break
                }
            } else {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                    selectedTab = tab
                }
            }
        } label: {
            Image(systemName: tab.systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(isSelected ? .white : Color.gray.opacity(0.55))
                .scaleEffect(isSelected ? 1.08 : 1.0)
                .frame(width: 42, height: 42)
                .background {
                    if isSelected {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            // Same id across all four tabs — SwiftUI animates
                            // this shape sliding from the old tab's position
                            // to the new one instead of cross-fading in place.
                            .matchedGeometryEffect(id: "tabHighlight", in: tabHighlight)
                    }
                }
        }
        .buttonStyle(TabPressStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in openBrowserSettings() },
            including: tab == .browser ? .all : .none
        )
        .frame(maxWidth: .infinity)
    }

    /// Long-press on the Browser icon: jump to the browser and open its settings.
    private func openBrowserSettings() {
        suppressNextTap = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        if selectedTab != .browser {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .browser }
            browserLoaded = true
        }
        // small delay so the browser layer exists before it hears the notification
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(name: .openBrowserSettings, object: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { suppressNextTap = false }
    }

    /// One fixed-width position in the bar. When the page changes the icon in
    /// the slot is replaced (not added), so layout never jumps — each slot
    /// spins/scales out and the new one in, staggered left → right.
    private func slot(_ index: Int) -> some View {
        let tab = page.tabs[index]
        let delay = Double(index) * 0.05
        return ZStack {
            tabButton(tab)
                .id(tab)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.2)
                            .combined(with: .opacity)
                            .animation(.spring(response: 0.38, dampingFraction: 0.7).delay(delay + 0.08)),
                        removal: .scale(scale: 0.2)
                            .combined(with: .opacity)
                            .animation(.easeIn(duration: 0.16).delay(delay * 0.5))
                    )
                )
        }
        .frame(maxWidth: .infinity)
    }

    private func swapPage() {
        // remember where we were on this page, restore the other page's tab
        if page == .primary { lastPrimary = selectedTab } else { lastSecondary = selectedTab }
        let next = page.toggled
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            page = next
            selectedTab = next == .primary ? lastPrimary : lastSecondary
            swapPulse = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { swapPulse = false }
        }
    }

    private var swapButton: some View {
        Button {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            swapPage()
        } label: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .rotationEffect(.degrees(page == .secondary ? 180 : 0))
                .frame(width: 46, height: 46)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.blue, Color.blue.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: Color.blue.opacity(0.5), radius: swapPulse ? 12 : 6, y: 3)
                )
                .scaleEffect(swapPulse ? 1.12 : 1.0)
                .offset(y: -10)
        }
        .buttonStyle(TabPressStyle())
        .frame(maxWidth: .infinity)
    }
}
