//
//  BrowserBottomDock.swift
//  Grim
//
//  The browser's address bar: a solid black strip right on top of the app's tab bar
//  (MainAppView), so the two read as one block.
//
//   • Search line (Show/Hide arrow · address · reload · "…") is always there.
//   • The toolbar (Back · Forward · Share · Bookmarks · Tabs · Settings) sits above
//     it, behind the Show/Hide arrow; the buttons come in one after another.
//   • Safari-style scrolling: scroll down and the address field shrinks into a small
//     centred pill with just the site name (the other controls slide away and the
//     strip gets shorter). Scroll up, reach the top, or tap the pill to bring it back.
//   • Icons have no background and use the same accent gradient + glow as the
//     ∞ button in the tab bar (AccentThemeManager's `fab` → `accent`).
//
//  BrowserDownloadView lays it out under the web view, so the page always ends
//  exactly at the strip.
//
//  Requires iOS 17+.
//

import SwiftUI
import WebKit

// MARK: - Look

/// Same fill and edge as MainAppView's tab bar capsule.
private enum DockLook {
    static let fill = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let edge = LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                     startPoint: .top, endPoint: .bottom)
    static let hairline = Color.white.opacity(0.07)
    static let disabled = Color.white.opacity(0.22)
}

// MARK: - Dock

struct BrowserBottomDock<MenuItems: View>: View {
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject private var settings = BrowserSettingsStore.shared
    @ObservedObject private var accentTheme = AccentThemeManager.shared
    /// Find on Page: its bar replaces the address line while open.
    @ObservedObject private var find: FindOnPageController
    var focused: FocusState<Bool>.Binding
    /// Shows the small dot on the "…" button while downloads are running.
    let hasDownloads: Bool
    let onSubmit: () -> Void
    let onReload: () -> Void
    let onShowTabs: () -> Void
    let onShowBookmarks: () -> Void
    let onShowSettings: () -> Void
    let menuItems: MenuItems

    /// Toolbar row chosen with the Show/Hide arrow. Kept while the bar is minimized,
    /// so the toolbar comes back with it.
    @State private var toolbarShown = false
    /// Drives the staggered entrance of the toolbar buttons.
    @State private var revealed = false
    @Namespace private var morph
    /// Follows a sideways swipe on the address field (swipe to change tab).
    @State private var swipeOffset: CGFloat = 0
    @ObservedObject private var extras = BrowserExtras.shared
    /// Dynamic Type: dock text grows with the system text size, capped so the strip keeps its shape.
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    private var ts: CGFloat { min(max(typeScale, 0.85), 1.35) }

    private let spring = Animation.spring(response: 0.4, dampingFraction: 0.84)
    /// Scroll minimize: a touch softer, like Safari.
    private let collapseSpring = Animation.spring(response: 0.45, dampingFraction: 0.86)

    init(
        viewModel: BrowserViewModel,
        focused: FocusState<Bool>.Binding,
        hasDownloads: Bool,
        onSubmit: @escaping () -> Void,
        onReload: @escaping () -> Void,
        onShowTabs: @escaping () -> Void,
        onShowBookmarks: @escaping () -> Void,
        onShowSettings: @escaping () -> Void,
        @ViewBuilder menuItems: () -> MenuItems
    ) {
        self.viewModel = viewModel
        self._find = ObservedObject(wrappedValue: viewModel.findOnPage)
        self.focused = focused
        self.hasDownloads = hasDownloads
        self.onSubmit = onSubmit
        self.onReload = onReload
        self.onShowTabs = onShowTabs
        self.onShowBookmarks = onShowBookmarks
        self.onShowSettings = onShowSettings
        self.menuItems = menuItems()
    }

    private var isFocused: Bool { focused.wrappedValue }
    private var isPrivate: Bool { viewModel.activeTabIsIncognito }
    /// Minimized while the page is scrolled down (never while typing).
    /// Never while Find on Page is open (jumping to a match scrolls the page).
    private var isCompact: Bool { viewModel.chromeHidden && !isFocused && !find.isActive }
    private var showsToolbar: Bool { toolbarShown && !isFocused && !isCompact && !find.isActive }

    // MARK: Theme (matches the ∞ button)

    private var fab: Color { accentTheme.current.fab }

    private var iconGradient: LinearGradient {
        LinearGradient(colors: [fab, accentTheme.current.accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var privateGradient: LinearGradient {
        LinearGradient(colors: [Design.sky, Design.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsToolbar {
                toolbarRow
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear {
                        revealed = false
                        DispatchQueue.main.async { revealed = true }
                    }
                    .onDisappear { revealed = false }
            }

            ZStack {
                if find.isActive {
                    FindOnPageBar(controller: find, tint: themed)
                        .transition(.opacity)
                } else if isCompact {
                    compactPill
                        .transition(.opacity)
                } else {
                    searchLine
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, isCompact ? 5 : (showsToolbar ? 2 : 8))
            .padding(.bottom, isCompact ? 5 : 8)
        }
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .overlay(alignment: .top) { progressEdge }
        .clipped()
        .animation(spring, value: showsToolbar)
        .animation(collapseSpring, value: isCompact)
        .animation(spring, value: find.isActive)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isFocused)
        // Swipe the strip up / down to show / hide the toolbar (up also restores a minimized bar).
        .simultaneousGesture(
            DragGesture(minimumDistance: 14).onEnded { v in
                guard !isFocused, !find.isActive, abs(v.translation.width) < 60 else { return }
                if v.translation.height < -20 {
                    if isCompact { expandFromCompact() } else { setToolbar(true) }
                } else if v.translation.height > 20 {
                    setToolbar(false)
                }
            }
        )
    }

    private func setToolbar(_ show: Bool, haptic: Bool = true) {
        guard show != toolbarShown else { return }
        if haptic { UIImpactFeedbackGenerator(style: show ? .medium : .light).impactOccurred() }
        withAnimation(spring) { toolbarShown = show }
    }

    private func expandFromCompact() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(collapseSpring) { viewModel.chromeHidden = false }
    }

    /// Load progress on the strip's top edge; a hairline when idle.
    private var progressEdge: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(DockLook.hairline)
            if viewModel.isLoading {
                GeometryReader { geo in
                    Capsule()
                        .fill(iconGradient)
                        .frame(width: geo.size.width * max(viewModel.loadingProgress, 0.06))
                        .shadow(color: fab.opacity(0.6), radius: 3)
                        .animation(.easeOut(duration: 0.2), value: viewModel.loadingProgress)
                }
                .transition(.opacity)
            }
        }
        .frame(height: viewModel.isLoading ? 2 : 1)
    }

    // MARK: Compact pill (scrolled down)

    private var compactPill: some View {
        Button(action: expandFromCompact) {
            HStack(spacing: 6) {
                compactIcon
                    .matchedGeometryEffect(id: "icon", in: morph)
                Text(idleParts.host.isEmpty ? "Search" : idleParts.host)
                    .font(.system(size: 13 * ts, weight: .semibold, design: .rounded))
                    .foregroundColor(Design.textPrimary)
                    .lineLimit(1)
                    .matchedGeometryEffect(id: "host", in: morph)
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background {
                Capsule()
                    .fill(DockLook.fill)
                    .matchedGeometryEffect(id: "field", in: morph)
            }
            .overlay(Capsule().stroke(isPrivate ? AnyShapeStyle(Design.sky.opacity(0.35)) : AnyShapeStyle(DockLook.edge),
                                      lineWidth: 1))
            .contentShape(Capsule().inset(by: -8))
        }
        .buttonStyle(BottomDockPressStyle())
        .frame(maxWidth: .infinity)   // centred, like Safari
        .accessibilityLabel("Show address bar")
    }

    @ViewBuilder
    private var compactIcon: some View {
        if let favicon = viewModel.activeFavicon {
            Image(uiImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 13)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: isPrivate ? "eyeglasses" : (isInsecure ? "exclamationmark.triangle.fill" : "magnifyingglass"))
                .font(.system(size: 11 * ts, weight: .bold))
                .foregroundStyle(isInsecure ? AnyShapeStyle(Color.orange) : AnyShapeStyle(themed))
        }
    }

    // MARK: Search line

    private var searchLine: some View {
        HStack(spacing: 6) {
            if !isFocused {
                arrowButton
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            addressField

            if isFocused {
                Button("Cancel") { focused.wrappedValue = false }
                    .font(.system(size: 14 * ts, weight: .semibold, design: .rounded))
                    .foregroundStyle(themed)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                HStack(spacing: 2) {
                    iconButton(viewModel.isLoading ? "xmark" : "arrow.clockwise",
                               label: viewModel.isLoading ? "Stop loading" : "Reload page", action: onReload)
                    moreMenu
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    /// Show/Hide arrow for the toolbar row.
    private var arrowButton: some View {
        Button { setToolbar(!toolbarShown) } label: {
            themedIcon("chevron.up", size: 17, weight: .bold)
                .rotationEffect(.degrees(toolbarShown ? 180 : 0))
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(BottomDockPressStyle())
        .accessibilityLabel(toolbarShown ? "Hide toolbar" : "Show toolbar")
    }

    // MARK: Address field

    private var displayURL: URL? { viewModel.currentURL ?? URL(string: viewModel.addressText) }

    private var isInsecure: Bool { displayURL?.scheme?.lowercased() == "http" }

    private var idleParts: (host: String, rest: String) {
        guard let url = displayURL, let host = url.host, !host.isEmpty else {
            return (viewModel.addressText, "")
        }
        var h = host
        if h.hasPrefix("www.") { h.removeFirst(4) }
        var rest = url.path == "/" ? "" : url.path
        if let q = url.query, !q.isEmpty { rest += "?" + q }
        return (h, rest)
    }

    private var addressField: some View {
        HStack(spacing: 9) {
            leadingIcon
                .frame(width: 18)
                .matchedGeometryEffect(id: "icon", in: morph)
                .contentShape(Rectangle().inset(by: -10))
                // Lock / warning / site icon opens Site Info (certificate, cookies, text size).
                .highPriorityGesture(TapGesture().onEnded {
                    guard !isFocused, viewModel.currentURL != nil else { focused.wrappedValue = true; return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.showSiteInfo = true
                })
                .accessibilityAddTraits(viewModel.currentURL != nil && !isFocused ? .isButton : [])
                .accessibilityHint(viewModel.currentURL != nil && !isFocused ? "Shows site info" : "")

            ZStack(alignment: .leading) {
                TextField("Search or enter address", text: $viewModel.addressText)
                    .focused(focused)
                    .font(.system(size: 15 * ts, design: .rounded))
                    .foregroundColor(Design.textPrimary)
                    .tint(fab)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .onSubmit { onSubmit() }
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(isFocused)

                if !isFocused {
                    let parts = idleParts
                    HStack(spacing: 0) {
                        Text(parts.host)
                            .font(.system(size: 14 * ts, weight: .semibold, design: .rounded))
                            .foregroundColor(Design.textPrimary)
                            .layoutPriority(1)
                            .matchedGeometryEffect(id: "host", in: morph)
                        if !parts.rest.isEmpty {
                            Text(parts.rest)
                                .font(.system(size: 12 * ts, design: .rounded))
                                .foregroundColor(Design.textTertiary)
                                .truncationMode(.tail)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isFocused && !viewModel.addressText.isEmpty {
                Button { viewModel.addressText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15 * ts))
                        .foregroundColor(Design.textTertiary)
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            } else if !isFocused && isPrivate {
                Text("PRIVATE")
                    .font(.system(size: 8 * ts, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(Design.sky)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Design.sky.opacity(0.14), in: Capsule())
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 40)
        .background {
            Capsule()
                .fill(DockLook.fill)
                .matchedGeometryEffect(id: "field", in: morph)
        }
        .overlay(Capsule().stroke(fieldBorder, lineWidth: isFocused ? 1.5 : 1))
        .shadow(color: fab.opacity(isFocused ? 0.35 : 0), radius: 10, y: 2)
        .contentShape(Capsule())
        .offset(x: swipeOffset)
        .onTapGesture { if !isFocused { focused.wrappedValue = true } }
        // Swipe the address field sideways to go to the next / previous tab (like Safari).
        .gesture(addressSwipe, including: isFocused ? .subviews : .all)
        .accessibilityAction(named: "Next tab") { viewModel.switchToAdjacentTab(1) }
        .accessibilityAction(named: "Previous tab") { viewModel.switchToAdjacentTab(-1) }
    }

    private var addressSwipe: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                swipeOffset = v.translation.width * 0.35
            }
            .onEnded { v in
                let horizontal = abs(v.translation.width) > abs(v.translation.height) * 1.5
                let far = abs(v.translation.width) > 70 || abs(v.predictedEndTranslation.width) > 160
                if horizontal && far {
                    // Swipe left = next tab, right = previous, the way the content moves.
                    if viewModel.switchToAdjacentTab(v.translation.width < 0 ? 1 : -1) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } else {
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }
                }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { swipeOffset = 0 }
            }
    }

    private var fieldBorder: AnyShapeStyle {
        if isFocused { return AnyShapeStyle(iconGradient) }
        if isPrivate { return AnyShapeStyle(Design.sky.opacity(0.35)) }
        return AnyShapeStyle(DockLook.edge)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if isFocused {
            themedIcon("magnifyingglass", size: 12, weight: .semibold, glow: false)
        } else if isInsecure {
            // Before the favicon: a site icon used to hide the "not secure" warning on http:// pages.
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11 * ts, weight: .semibold))
                .foregroundColor(.orange)
                .accessibilityLabel("Not secure")
        } else if let favicon = viewModel.activeFavicon {
            Image(uiImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else if isPrivate {
            Image(systemName: "eyeglasses")
                .font(.system(size: 12 * ts, weight: .semibold))
                .foregroundColor(Design.sky)
        } else {
            Image(systemName: "lock.fill")
                .font(.system(size: 11 * ts, weight: .semibold))
                .foregroundColor(Design.textTertiary)
        }
    }

    // MARK: Themed icons (no background)

    /// The ∞ look: accent gradient, private tabs in sky.
    private var themed: AnyShapeStyle { isPrivate ? AnyShapeStyle(privateGradient) : AnyShapeStyle(iconGradient) }

    private func themedIcon(_ symbol: String, size: CGFloat, weight: Font.Weight = .semibold,
                            enabled: Bool = true, glow: Bool = true) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * ts, weight: weight))
            .foregroundStyle(enabled ? themed : AnyShapeStyle(DockLook.disabled))
            .shadow(color: (isPrivate ? Design.sky : fab).opacity(enabled && glow ? 0.55 : 0), radius: 5)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            themedIcon(symbol, size: 18)
                .frame(width: 38, height: 40)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(BottomDockPressStyle())
        .accessibilityLabel(label)
    }

    private var moreMenu: some View {
        Menu {
            Button { viewModel.showFindOnPage() } label: {
                Label("Find on Page", systemImage: "text.magnifyingglass")
            }
            .disabled(viewModel.currentURL == nil)
            Button { viewModel.openReader() } label: {
                Label("Reader View", systemImage: "doc.plaintext")
            }
            .disabled(viewModel.currentURL == nil)
            Button { viewModel.showSiteInfo = true } label: {
                Label("Site Info & Text Size", systemImage: "info.circle")
            }
            .disabled(viewModel.currentURL == nil)
            Button { viewModel.showWatchLibrary = true } label: {
                Label("Watch Library", systemImage: "play.tv")
            }
            menuItems
        } label: {
            themedIcon("ellipsis", size: 19, weight: .bold)
                .frame(width: 38, height: 40)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    // Progress ring while files download; the plain dot when only finished ones are new.
                    DownloadProgressRing(engine: viewModel.engine, tint: AnyShapeStyle(iconGradient), fallbackDot: hasDownloads)
                        .offset(x: -3, y: 5)
                }
        }
        .accessibilityLabel("More")
    }

    // MARK: Toolbar row (behind the arrow)

    private var toolbarRow: some View {
        let url = viewModel.currentURL
        let saved = settings.isBookmarked(url)
        return HStack(spacing: 0) {
            toolbarButton("chevron.left", index: 0, enabled: viewModel.canGoBack, label: "Back") { viewModel.goBack() }
                .contextMenu { historyMenu(forward: false) }
            toolbarButton("chevron.right", index: 1, enabled: viewModel.canGoForward, label: "Forward") { viewModel.goForward() }
                .contextMenu { historyMenu(forward: true) }

            Group {
                if let url {
                    ShareLink(item: url) { toolbarIcon("square.and.arrow.up") }
                        .accessibilityLabel("Share")
                } else {
                    toolbarIcon("square.and.arrow.up", enabled: false)
                }
            }
            .frame(maxWidth: .infinity)
            .reveal(index: 2, shown: revealed)

            toolbarButton(saved ? "bookmark.fill" : "bookmark", index: 3, label: "Bookmarks") { onShowBookmarks() }
                .contextMenu {
                    if let url {
                        Button {
                            BrowserSettingsStore.shared.toggleBookmark(url: url, title: viewModel.webView?.title)
                        } label: {
                            Label(saved ? "Remove Bookmark" : "Add Bookmark", systemImage: saved ? "bookmark.slash" : "bookmark")
                        }
                    }
                }

            tabsButton
                .reveal(index: 4, shown: revealed)

            toolbarButton("slider.horizontal.3", index: 5, label: "Browser settings") { onShowSettings() }
        }
    }

    private var tabsButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onShowTabs()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(themed, lineWidth: 1.8)
                    .frame(width: 22, height: 18)
                Text("\(viewModel.tabs.count)")
                    .font(.system(size: 11 * ts, weight: .bold, design: .rounded))
                    .foregroundStyle(themed)
            }
            .shadow(color: (isPrivate ? Design.sky : fab).opacity(0.55), radius: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(BottomDockPressStyle())
        .accessibilityLabel("Tabs, \(viewModel.tabs.count) open")
        .contextMenu {
            Button { viewModel.newTab() } label: {
                Label("New Tab", systemImage: "plus.square.on.square")
            }
            if !extras.recentlyClosed.isEmpty {
                Button { viewModel.reopenClosedTab() } label: {
                    Label("Reopen Closed Tab", systemImage: "arrow.uturn.backward")
                }
                Menu {
                    ForEach(extras.recentlyClosed) { closed in
                        Button(closed.title) { viewModel.reopenClosedTab(closed.id) }
                    }
                    Divider()
                    Button("Clear List", role: .destructive) { extras.clearClosed() }
                } label: {
                    Label("Recently Closed", systemImage: "clock.arrow.circlepath")
                }
            }
            Button { viewModel.newTab(incognito: true) } label: {
                Label("New Private Tab", systemImage: "eyeglasses")
            }
            Button { viewModel.showHomeScreen() } label: {
                Label("Open Home Screen", systemImage: "house")
            }
            Divider()
            Button(role: .destructive) {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                viewModel.closeAllTabs(incognito: isPrivate)
            } label: {
                Label(isPrivate ? "Close All Private Tabs" : "Close All Tabs", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func historyMenu(forward: Bool) -> some View {
        let items = viewModel.historyItems(forward: forward)
        if items.isEmpty {
            Text(forward ? "No pages ahead" : "No earlier pages")
        } else {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.go(to: item)
                } label: {
                    Label((item.title?.isEmpty == false ? item.title : item.url.host) ?? item.url.absoluteString,
                          systemImage: "clock")
                }
            }
        }
    }

    private func toolbarIcon(_ symbol: String, enabled: Bool = true) -> some View {
        themedIcon(symbol, size: 19, enabled: enabled)
            .frame(height: 42)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
    }

    private func toolbarButton(_ symbol: String, index: Int, enabled: Bool = true, label: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) { toolbarIcon(symbol, enabled: enabled) }
            .buttonStyle(BottomDockPressStyle())
            .accessibilityLabel(label)
            .disabled(!enabled)
            .frame(maxWidth: .infinity)
            .reveal(index: index, shown: revealed)
    }
}

// MARK: - Helpers

/// Scale-down while held.
private struct BottomDockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private extension View {
    /// Toolbar buttons rise in one after another, left to right.
    func reveal(index: Int, shown: Bool) -> some View {
        self
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
            .scaleEffect(shown ? 1 : 0.6)
            .animation(.spring(response: 0.4, dampingFraction: 0.7).delay(shown ? 0.05 + Double(index) * 0.035 : 0),
                       value: shown)
    }
}
