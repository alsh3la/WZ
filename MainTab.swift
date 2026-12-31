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
        case .primary:   return [.inbox, .tvShows, .folder, .menu]
        case .secondary: return [.browser, .perks, .music, .more]
        }
    }
}

enum MainTab: Int, CaseIterable {
    // Page 1 (Inbox, Watch, Library, Menu)
    case inbox
    case perks      // Game Hub — shown on page 2
    case folder
    case menu
    // Page 2 (Browser, Game Hub, Music, More)
    case browser
    case tvShows    // Movies / TV Shows — shown on page 1
    case music
    case more

    var page: TabPage {
        switch self {
        case .inbox, .tvShows, .folder, .menu: return .primary
        case .browser, .perks, .music, .more: return .secondary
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

// MARK: - Library source + long-press menus

/// What the Library tab shows. Chosen from the Library icon's long-press menu and remembered.
enum LibraryTabSource: String, CaseIterable {
    case documents, r2

    var title: String { self == .documents ? "Documents" : "Cloudflare R2" }
    var symbol: String { self == .documents ? "folder.fill" : "cloud.fill" }
}

/// Tabs that own a long-press menu. One menu is open at a time.
fileprivate enum TabMenu {
    case watch, browser, library

    var tab: MainTab {
        switch self {
        case .watch:   return .tvShows
        case .browser: return .browser
        case .library: return .folder
        }
    }
    var width: CGFloat { self == .watch ? 170 : 220 }
    var itemCount: Int { self == .watch ? 4 : 2 }
    /// Same 44-pt pills with 10-pt gaps the menus have always used.
    var height: CGFloat { CGFloat(itemCount) * 44 + CGFloat(itemCount - 1) * 10 }
}

fileprivate extension MainTab {
    var menu: TabMenu? {
        switch self {
        case .tvShows: return .watch
        case .browser: return .browser
        case .folder:  return .library
        default:       return nil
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

/// Where every tab icon sits, so a long-press menu can float right above its icon.
private struct TabAnchorsKey: PreferenceKey {
    static var defaultValue: [MainTab: Anchor<CGRect>] = [:]
    static func reduce(value: inout [MainTab: Anchor<CGRect>], nextValue: () -> [MainTab: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

// MARK: - Press Feedback

/// Tactile scale-down while held, spring back on release — applied to every
/// button in the tab bar so taps feel responsive, not just decorative.
struct TabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Main App View

struct MainAppView: View {
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var accentTheme = AccentThemeManager.shared  // Accent Theme (AccentTheme.swift)
    @State private var selectedTab: MainTab = .inbox
    @State private var tabBarHeight: CGFloat = 100 // sensible fallback until measured
    @StateObject private var downloadEngine = MultipartDownloadEngine(partCount: 4) // one shared engine for the Browser tab
    @State private var browserLoaded = false  // browser is created on first visit, then kept alive
    @State private var swapPulse: Bool = false
    @State private var suppressTapTab: MainTab?  // swallows the tap that follows a long-press (Browser / Watch)
    @AppStorage("library.selectedKind") private var libraryKindRaw = MediaKind.movie.rawValue  // read by MediaLibraryView
    @State private var openMenu: TabMenu?           // long-press menu currently floating above a tab icon
    @AppStorage("library.source") private var librarySourceRaw = LibraryTabSource.documents.rawValue
    // Owned here (not by the R2 view) so the bucket, folder and any running transfer survive
    // switching tabs — the tab content below is rebuilt on every switch.
    @StateObject private var r2Model = R2BrowserModel(auth: .shared)
    @State private var showPasswordManager = false  // PasswordManager.swift
    @AppStorage("watch.showsStreaming") private var watchShowsStreaming = false  // Watch tab shows the add-on streaming UI (StreamingRootView.swift)
    @AppStorage("watch.showsJellyfin") private var watchShowsJellyfin = false  // Watch tab shows Jellyfin instead of Movies / TV Shows (JellyfinSetupView.swift)
    @ObservedObject private var sharedRouter = IncomingURLRouter.shared
    @State private var apiRouter = APIManagerRouter.shared  // API Manager from anywhere (APIManagerRouter.swift)
    @State private var cobaltRequest: CobaltRequest?  // Cobalt sheet opened from a shared social link
    @State private var importSummary: String?         // result of importing files shared into the app
    @State private var page: TabPage = .primary
    @State private var lastPrimary: MainTab = .inbox      // remembered tab per page
    @State private var lastSecondary: MainTab = .browser
    @State private var menuPath = NavigationPath() // lets re-tapping the Menu icon pop back to MenuView's root
    @State private var folderPath = NavigationPath() // re-tapping Library pops to the Documents root
    @State private var perksPath = NavigationPath() // lets re-tapping the Perks icon pop back to GameHubView's choice screen
    @Namespace private var tabHighlight // drives the sliding selection pill between icons
    private let titleBar = TitleBarSettings.shared  // style + options (TitleBarCustomiserView.swift)
    @ObservedObject private var scrollObserver = TitleBarScrollObserver.shared  // Floating Tab Bar (beta)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                if showsTitleBar {
                    // Laid out in the VStack (not a safeAreaInset) so nested NavigationStacks can't slide under it.
                    MainTitleBar(page: page, onPage: selectPage,
                                 onAvatar: showMenuTab, onSearch: showBrowserForExtension)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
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
                        // Library: Documents browser + mini terminal (FileManager.swift), or the
                        // Cloudflare R2 browser (long-press the Library icon to switch).
                        // R2 has no nested NavigationStack, so like Music it needs no extra inset.
                        if librarySource == .r2 {
                            R2BrowserView(auth: .shared, model: r2Model)
                        } else {
                            LibraryView(path: $folderPath, bottomInset: tabBarHeight)
                                .environment(\.downloadEngine, downloadEngine)   // Thunder menu › ADM
                        }

                    case .browser:
                        // Rendered by `browserLayer` below (kept alive across tab switches)
                        Color.clear

                    case .tvShows:
                        // TV library: pick a Documents folder, list MP4s by folder/episode name (TVShowsView.swift)
                        // Movies / TV Shows (long-press the Watch icon to switch) + the Add Folder flow
                        // bottomInset: the pushed show/episode screen lives in a nested
                        // NavigationStack and doesn't inherit the tab bar's safe-area inset.
                        // Jellyfin (chosen in the same long-press menu) takes over this tab:
                        // first-time setup form, then the streaming library.
                        if watchShowsStreaming {
                            StreamingRootView(bottomInset: tabBarHeight)
                        } else if watchShowsJellyfin {
                            JellyfinEntryView(embedded: true, bottomInset: tabBarHeight)
                        } else {
                            MediaLibraryView(bottomInset: tabBarHeight)
                        }

                    case .music:
                        // Library of audio files in Documents + player (MusicPlayer.swift)
                        MusicView(bottomInset: 0) // tab bar space already reserved by MainAppView's safeAreaInset

                    case .more:
                        // RScod task list + Mac sync (RScod.swift, RSCodView.swift)
                        RSCodView(bottomInset: tabBarHeight)
                    }
                }
                // New id when the accent theme changes, so every screen re-reads its colors.
                // (The browser layer below is outside this group and keeps its state.)
                .id(accentTheme.revision)
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: selectedTab)
            .animation(.snappy(duration: 0.25), value: showsTitleBar)

            if browserLoaded || selectedTab == .browser {
                browserLayer
            }
        }
        .onChange(of: titleBar.config.floatingTabBar, initial: true) { _, on in
            if on { scrollObserver.start() } else { scrollObserver.stop() }
        }
        .onChange(of: selectedTab) { _, new in
            scrollObserver.reset()   // new screen starts docked
            if new == .browser { browserLoaded = true }
            // Close a floating menu when the user lands somewhere else (tab changed by a
            // share import, the avatar, a deep link…); landing on its own tab keeps it.
            if let m = openMenu, new != m.tab { openMenu = nil }
        }
        .onChange(of: page) { _, _ in openMenu = nil }
        // A page sent from the Chrome extension: jump to the Browser tab (it opens the link itself).
        .onReceive(ExtensionBridge.shared.incoming) { _ in showBrowserForExtension() }
        // A link sent from the iOS share sheet (grim://open?url=…): same behaviour. The
        // publisher replays its current value, so a cold launch via the share sheet is covered;
        // the browser's view model then consumes the URL and opens it.
        .onReceive(IncomingURLRouter.shared.$pendingURL.compactMap { $0 }) { _ in
            showBrowserForExtension()
        }
        // Note editor → "Open in Browser": same jump; the browser's view model opens the file.
        .onReceive(BrowserOpenRequests.shared.$pendingFile.compactMap { $0 }) { _ in
            showBrowserForExtension()
        }
        // grim://screen-meter: measure a PC screen with the camera.
        .fullScreenCover(item: $sharedRouter.screenMeter) { request in
            NavigationStack {
                ScreenMeterView(url: request.url) { sharedRouter.screenMeter = nil }
            }
        }
        // grim://remote and the shortcut "Control my PC".
        .fullScreenCover(isPresented: $sharedRouter.pcRemote) {
            NavigationStack {
                PCRemoteView(openLast: true) { sharedRouter.pcRemote = false }
            }
            .preferredColorScheme(.dark)
        }
        // Files shared into the app from the share sheet (grim://import).
        .onReceive(sharedRouter.$importRequested.filter { $0 }) { _ in
            runShareImport()
        }
        // Audio opened from the Library: switch to Music (page 2) and play it.
        .onReceive(NotificationCenter.default.publisher(for: .playInMusicTab)) { n in
            guard let url = n.userInfo?["url"] as? URL else { return }
            openInMusicTab(url, queue: (n.userInfo?["queue"] as? [URL]) ?? [url])
        }
        // "Show in Folder" in the browser's Current Downloads sheet: open Library (Documents) and
        // push Documents/Downloads. LibraryView's path takes folder URLs.
        .onReceive(NotificationCenter.default.publisher(for: .showDownloadsFolder)) { _ in
            showLibrary()
            let downloads = LibraryStore.documents.appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            if !folderPath.isEmpty { folderPath.removeLast(folderPath.count) }
            folderPath.append(downloads)
        }
        .alert("Files Imported", isPresented: Binding(get: { importSummary != nil },
                                                      set: { if !$0 { importSummary = nil } })) {
            Button("Open Library") { showLibrary() }
            Button("OK", role: .cancel) {}
        } message: {
            Text(importSummary ?? "")
        }
        .onAppear {
            // Cold launch via an extension QR link can arrive before this view subscribes.
            if !ExtensionBridge.shared.pending.isEmpty { showBrowserForExtension() }
            // Pick up files a share action left behind if the app wasn't opened in time.
            runShareImport(silentWhenEmpty: true)
            // Lock Screen / Dynamic Island for Drop transfers and downloads (GrimLiveActivityCenter.swift).
            GrimLiveActivityCenter.shared.start(browserEngine: downloadEngine)
            // Connects to a paired car, if there is one (CarLink.swift).
            CarLink.shared.start()
        }
        .task {
            // Resolved once, up front, so it's already answered by the
            // time a background meta-alert scan needs to know whether it
            // can push a local notification.
            await LoadoutChangeMonitor.shared.requestNotificationPermissionIfNeeded()
            // Once per session: shows the update sheet if the selected Gist has a newer version.
            AppUpdateChecker.shared.check()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {   // no default 8-pt gap above the tab bar
            tabBarContainer
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: TabBarHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .onPreferenceChange(TabBarHeightKey.self) { height in
            if height > 0 { tabBarHeight = height }
        }
        .overlayPreferenceValue(TabAnchorsKey.self) { anchors in
            tabMenuOverlay(anchors)
        }
        .sheet(isPresented: $showPasswordManager) {
            PasswordManagerView()
        }
        // Shared TikTok / X / Instagram / ... link: choose Downloader or Browser.
        .sheet(item: $sharedRouter.pendingChoice) { link in
            SharedLinkChooserSheet(
                link: link,
                onOpenBrowser: { sharedRouter.openInBrowser(link.url) },
                onDownload: {
                    sharedRouter.pendingChoice = nil
                    // Let the chooser finish dismissing before presenting the next sheet.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        cobaltRequest = CobaltRequest(url: link.url)
                    }
                }
            )
        }
        .sheet(item: $cobaltRequest) { request in
            CobaltView(engine: downloadEngine, initialURL: request.url.absoluteString, autoStart: true)
        }
        // API Manager opened by a service with no screen of its own (gates and UIKit present locally).
        .sheet(item: $apiRouter.request) { request in
            APIManagerSheet(initial: request.provider)
        }
        .tint(accentTheme.current.accent)
        .preferredColorScheme(.dark)
    }

    /// Moves files waiting in the share inbox into Documents and reports the result.
    private func runShareImport(silentWhenEmpty: Bool = true) {
        sharedRouter.importRequested = false
        Task.detached {
            let result = SharedInbox.importAll()
            await MainActor.run {
                if result.count > 0 {
                    // LibraryFolderView listens for this and reloads its file list.
                    NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    let list = result.names.prefix(3).joined(separator: ", ")
                    let more = result.count > 3 ? " and \(result.count - 3) more" : ""
                    importSummary = "Added \(list)\(more) to your Documents."
                        + (result.failed > 0 ? " \(result.failed) couldn't be imported." : "")
                } else if result.failed > 0 {
                    importSummary = "\(result.failed) file\(result.failed == 1 ? "" : "s") couldn't be imported."
                }
            }
        }
    }

    /// Jumps to Music (page 2) and plays `url` with `queue` as the playlist.
    private func openInMusicTab(_ url: URL, queue: [URL]) {
        openMenu = nil
        if page == .primary { lastPrimary = selectedTab }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            page = .secondary
            selectedTab = .music
        }
        Task {
            let selected = await MusicScanner.loadMetadata(url)
            let list = queue.map { u in
                u == url ? selected
                         : MusicTrack(url: u, title: u.deletingPathExtension().lastPathComponent,
                                      artist: "", album: "", duration: 0)
            }
            MusicPlayerEngine.shared.play(selected, in: list)
        }
    }

    /// Jumps to the Library tab (page 1) after an import.
    private func showLibrary() {
        librarySourceRaw = LibraryTabSource.documents.rawValue   // imports land in Documents, not R2
        if page == .secondary { lastSecondary = selectedTab }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            page = .primary
            selectedTab = .folder
        }
    }

    // MARK: Title bar / tab bar style

    private var librarySource: LibraryTabSource { LibraryTabSource(rawValue: librarySourceRaw) ?? .documents }

    private var barStyle: TitleBarStyle { titleBar.config.style }

    private var showsTitleBar: Bool {
        barStyle.usesTitleBar && titleBar.config.showsTitleBar && selectedTab != .browser
    }

    /// Floating Tab Bar (beta) is on and the current screen is scrolled away from the top.
    private var floatsTabBar: Bool {
        titleBar.config.floatingTabBar && scrollObserver.isScrolled
    }

    /// Title-bar page tabs: go to `target` page (no-op if already there).
    private func selectPage(_ target: TabPage) {
        if page != target { swapPage() }
    }

    /// Title-bar avatar: open the Menu tab (page 1); tapping it again pops to the Menu root.
    private func showMenuTab() {
        if selectedTab == .menu {
            if !menuPath.isEmpty { menuPath.removeLast(menuPath.count) }
            return
        }
        if page == .secondary { lastSecondary = selectedTab }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            page = .primary
            selectedTab = .menu
        }
    }

    private func swapTapped() {
        if titleBar.config.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        swapPage()
    }

    @ViewBuilder
    private var tabBarContainer: some View {
        if barStyle == .classic { customTabBar } else { socialTabBar }
    }

    private var socialTabBar: some View {
        SocialTabBar(style: barStyle) {
            slot(0)
            slot(1)
            SocialSwapButton(style: barStyle, page: page, pulse: swapPulse,
                             accent: accentTheme.current.fab,
                             icon: titleBar.config.swapIcon, action: swapTapped)
            slot(2)
            slot(3)
        }
        // Floating Tab Bar (beta): while scrolled, the flat bar lifts into a rounded
        // pill above the home indicator. clipShape also trims the background that
        // normally bleeds under the home indicator; content scrolls behind it.
        // Docked: mask stretched past the bottom so the home-indicator bleed stays visible.
        .mask {
            RoundedRectangle(cornerRadius: floatsTabBar ? 26 : 0, style: .continuous)
                .padding(.bottom, floatsTabBar ? 0 : -200)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(
                    LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.04)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                .opacity(floatsTabBar ? 1 : 0)
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(floatsTabBar ? 0.5 : 0), radius: 16, y: 8)
        .padding(.horizontal, floatsTabBar ? 14 : 0)
        .padding(.bottom, floatsTabBar ? 6 : 0)
        .animation(.snappy(duration: 0.3), value: floatsTabBar)
    }

    @ViewBuilder
    private func tabLabel(_ tab: MainTab, isSelected: Bool) -> some View {
        Group {
            if barStyle == .classic {
                classicTabLabel(tab, isSelected: isSelected)
            } else {
                SocialTabItem(tab: tab, isSelected: isSelected, style: barStyle,
                              showsLabel: titleBar.config.showsTabLabels)
            }
        }
        .overlay(alignment: .bottom) {
            selectionUnderline(isSelected)
                .offset(y: barStyle == .classic ? 7 : -3)
        }
    }

    /// Accent line under the selected icon; slides between tabs.
    @ViewBuilder
    private func selectionUnderline(_ isSelected: Bool) -> some View {
        if isSelected {
            Capsule()
                .fill(accentTheme.current.accent)
                .frame(width: 22, height: 4)
                .shadow(color: accentTheme.current.accent.opacity(0.55), radius: 4)
                .matchedGeometryEffect(id: "tabUnderline", in: tabHighlight)
                .allowsHitTesting(false)
        }
    }

    private func classicTabLabel(_ tab: MainTab, isSelected: Bool) -> some View {
        TabIconView(tab: tab, isSelected: isSelected, size: 18, weight: .semibold,
                    outlineWhenIdle: titleBar.config.iconPack != .classic,
                    idleColor: Color.gray.opacity(0.55))
            .scaleEffect(isSelected ? 1.08 : 1.0)
            .frame(width: 42, height: 42)
            .background {
                if isSelected {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        // Same id across all four tabs — SwiftUI animates
                        // this shape sliding from the old tab's position.
                        .matchedGeometryEffect(id: "tabHighlight", in: tabHighlight)
                }
            }
    }

    /// Creates the browser layer if it hasn't been opened yet (its view model then
    /// picks up the waiting link) and brings the Browser tab to the front.
    private func showBrowserForExtension() {
        browserLoaded = true
        guard selectedTab != .browser else { return }
        if page == .primary { lastPrimary = selectedTab }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            page = .secondary
            selectedTab = .browser
        }
    }

    // MARK: Browser (persistent)

    /// Lives in the ZStack permanently once opened, so pages, tabs and scroll
    /// position survive switching to other tabs. Hidden + non-interactive
    /// when another tab is selected.
    private var browserLayer: some View {
        let active = selectedTab == .browser
        return BrowserDownloadView(engine: downloadEngine, bottomInset: tabBarHeight, onExit: {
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
            if suppressTapTab == tab { suppressTapTab = nil; return }
            if titleBar.config.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

            if isSelected {
                switch tab {
                case .menu:
                    // Already on Menu: pop any pushed tool back to the Menu root.
                    if !menuPath.isEmpty {
                        menuPath.removeLast(menuPath.count)
                    }
                case .folder:
                    if librarySource == .r2 {
                        // Already on R2: folder → bucket root → buckets overview.
                        if !r2Model.showOverview {
                            if !r2Model.pathPrefix.isEmpty { r2Model.go(to: "") }
                            else { r2Model.showOverviewScreen() }
                        }
                    } else if !folderPath.isEmpty {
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
            tabLabel(tab, isSelected: isSelected)
        }
        .buttonStyle(TabPressStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if let menu = tab.menu { openTabMenu(menu) }
            },
            including: tab.menu != nil ? .all : .none
        )
        // VoiceOver / Switch Control can't long-press: expose the same menu as an action.
        .accessibilityActions {
            if let menu = tab.menu {
                Button("\(tab.label) options") { openTabMenu(menu) }
            }
        }
        .frame(maxWidth: .infinity)
        .anchorPreference(key: TabAnchorsKey.self, value: .bounds) { [tab: $0] }
    }

    // MARK: Long-press menus (Library / Watch / Browser)

    private func openTabMenu(_ menu: TabMenu) {
        suppressTapTab = menu.tab
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { openMenu = menu }
        // Safety net: the tap that follows the long-press is swallowed once; if it never
        // arrives, don't keep eating real taps.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if suppressTapTab == menu.tab { suppressTapTab = nil }
        }
    }

    private func closeTabMenu() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { openMenu = nil }
        // Choosing an option must never leave a stale "swallow the next tap" flag behind
        // (it used to linger for 2 s, so tapping the icon right after a choice did nothing).
        suppressTapTab = nil
    }

    @ViewBuilder
    private func tabMenuOverlay(_ anchors: [MainTab: Anchor<CGRect>]) -> some View {
        if let menu = openMenu, let anchor = anchors[menu.tab] {
            GeometryReader { proxy in
                let rect = proxy[anchor]
                let x = min(max(rect.midX, menu.width / 2 + 16), proxy.size.width - menu.width / 2 - 16)

                ZStack {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { closeTabMenu() }
                        .transition(.opacity)

                    VStack(spacing: 10) {
                        switch menu {
                        case .library:
                            ForEach(LibraryTabSource.allCases, id: \.self) { libraryOption($0) }
                        case .watch:
                            streamingOption()
                            jellyfinOption()
                            watchOption(.movie)
                            watchOption(.tvShow)
                        case .browser:
                            browserOption(symbol: "gearshape.fill", title: "Browser Settings") {
                                openBrowserSettings()
                            }
                            browserOption(symbol: "key.fill", title: "Password Manager") {
                                showPasswordManager = true
                            }
                        }
                    }
                    .frame(width: menu.width)
                    .position(x: x, y: rect.minY - 16 - menu.height / 2)
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    /// Library menu entry: Documents / Cloudflare R2. R2 shows a green dot when signed in.
    private func libraryOption(_ source: LibraryTabSource) -> some View {
        let selected = librarySource == source
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            librarySourceRaw = source.rawValue
            closeTabMenu()
            if selectedTab != .folder {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .folder }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: source.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(source == .r2 ? Color(red: 0.96, green: 0.51, blue: 0.13) : nil) // Cloudflare orange
                Text(source.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                } else if source == .r2, R2AuthManager.shared.authRecord != nil {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                }
            }
            .foregroundColor(selected ? .white : .white.opacity(0.85))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .overlay(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
        }
        .buttonStyle(TabPressStyle())
    }

    /// Top entry of the Watch menu (above Jellyfin). Switches the Watch tab to the
    /// add-on streaming UI: Discover, catalogs, details, player.
    private func streamingOption() -> some View {
        let selected = watchShowsStreaming
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            watchShowsStreaming = true
            closeTabMenu()
            if selectedTab != .tvShows {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .tvShows }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.45, blue: 1.0))
                Text("Stream")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .foregroundColor(selected ? .white : .white.opacity(0.9))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .overlay(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
        }
        .buttonStyle(TabPressStyle())
    }

    /// Top entry of the Watch menu. Switches the Watch tab to Jellyfin: the
    /// setup form the first time (no saved server), the library afterwards.
    private func jellyfinOption() -> some View {
        let selected = watchShowsJellyfin && !watchShowsStreaming
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            watchShowsStreaming = false
            watchShowsJellyfin = true
            closeTabMenu()
            if selectedTab != .tvShows {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .tvShows }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(red: 0.0, green: 0.64, blue: 0.86)) // Jellyfin blue
                Text("Jellyfin")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                } else if JellyfinClient.shared.isConnected {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                }
            }
            .foregroundColor(selected ? .white : .white.opacity(0.9))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .overlay(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
        }
        .buttonStyle(TabPressStyle())
    }

    private func watchOption(_ kind: MediaKind) -> some View {
        let selected = !watchShowsJellyfin && !watchShowsStreaming && libraryKindRaw == kind.rawValue
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            libraryKindRaw = kind.rawValue
            watchShowsJellyfin = false   // back from Jellyfin to the local library
            watchShowsStreaming = false
            closeTabMenu()
            if selectedTab != .tvShows {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .tvShows }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 16, weight: .semibold))
                Text(kind.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .foregroundColor(selected ? .white : .white.opacity(0.75))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .overlay(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
        }
        .buttonStyle(TabPressStyle())
    }

    // MARK: Browser long-press menu (Browser Settings / Password Manager)

    private func browserOption(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            closeTabMenu()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(
                Capsule()
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
        }
        .buttonStyle(TabPressStyle())
    }

    /// Jump to the browser and open its settings.
    private func openBrowserSettings() {
        if selectedTab != .browser {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { selectedTab = .browser }
            browserLoaded = true
        }
        // small delay so the browser layer exists before it hears the notification
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(name: .openBrowserSettings, object: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if suppressTapTab == .browser { suppressTapTab = nil }
        }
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
        Button(action: swapTapped) {
            SwapGlyph(icon: titleBar.config.swapIcon, page: page, size: 18, weight: .bold)
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [accentTheme.current.fab, accentTheme.current.fab.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: accentTheme.current.fab.opacity(0.5), radius: swapPulse ? 12 : 6, y: 3)
                )
                .scaleEffect(swapPulse ? 1.12 : 1.0)
                .offset(y: -10)
        }
        .buttonStyle(TabPressStyle())
        .frame(maxWidth: .infinity)
    }
}
