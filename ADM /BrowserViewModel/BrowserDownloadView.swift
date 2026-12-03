//
//  BrowserDesign.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  BrowserDownloadView.swift
//  Grim
//
//  The browser screen (web view, bottom dock, tabs, menus) and its downloads sheet.
//

import SwiftUI
import Combine
import WebKit

// MARK: - Browser + Queue Container

/// Matches the visual language from the Download Manager: same signature
/// gradient (cyan → sky), same gradient icon tiles, same glass cards.
private enum BrowserDesign {
    static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let sky = Color(red: 0.27, green: 0.55, blue: 1.0)

    static var signatureGradient: LinearGradient {
        LinearGradient(colors: [cyan, sky], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let cardFill = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.09)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.5)
    static let textTertiary = Color.white.opacity(0.32)
}

/// Draggable floating DevTools button. Tap to open the inspector; drag anywhere
/// and it snaps to the nearest side edge.
private struct FloatingInspectorButton: View {
    let action: () -> Void

    private let size: CGFloat = 46
    private let margin: CGFloat = 10

    @State private var anchor: CGPoint? = nil      // resting centre
    @State private var drag: CGSize = .zero
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let rest = anchor ?? CGPoint(x: geo.size.width - size / 2 - margin,
                                         y: geo.size.height * 0.62)
            Image(systemName: "ladybug.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .background(BrowserDesign.signatureGradient)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                .scaleEffect(isDragging ? 1.1 : 1)
                .opacity(isDragging ? 1 : 0.88)
                .position(x: rest.x + drag.width, y: rest.y + drag.height)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { v in
                            isDragging = true
                            drag = v.translation
                        }
                        .onEnded { v in
                            let y = min(max(rest.y + v.translation.height, size / 2 + margin),
                                        geo.size.height - size / 2 - margin)
                            let x = rest.x + v.translation.width
                            let snapX = x < geo.size.width / 2
                                ? size / 2 + margin
                                : geo.size.width - size / 2 - margin
                            anchor = CGPoint(x: snapX, y: y)
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                drag = .zero
                                isDragging = false
                            }
                        }
                )
                .onTapGesture(perform: action)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isDragging)
                .accessibilityLabel("Web Inspector")
        }
    }
}

struct BrowserDownloadView: View {
    @StateObject private var engine: MultipartDownloadEngine
    @StateObject private var browserVM: BrowserViewModel
    @State private var showTabs: Bool = false
    @State private var showBookmarks: Bool = false
    @State private var showDownloads: Bool = false
    /// Short-lived result pill for "Send Current Tab" (nil = hidden).
    @State private var sendToast: (text: String, icon: String, ok: Bool)?
    @State private var isSendingTab: Bool = false
    @FocusState private var addressFocused: Bool
    @StateObject private var suggestions = BrowserSuggestionEngine()
    /// Address text when editing began; used to restore it on cancel and to
    /// tell "tapped the bar" (show top sites) from "typed something".
    @State private var textBeforeEdit: String = ""
    @State private var committed: Bool = false
    @State private var showSettings: Bool = false
    @ObservedObject private var settings = BrowserSettingsStore.shared
    @AppStorage(TopColorSniffer.storageKey) private var matchSiteColor = true

    @Environment(\.dismiss) private var dismiss

    /// Called when the person taps the exit control. Defaults to dismissing
    /// this view via the environment, but callers presenting it some other
    /// way (not a sheet/fullScreenCover) can override it.
    var onExit: (() -> Void)?

    /// Height of the host app's tab bar, so the tab grid can keep clear of it.
    var bottomInset: CGFloat = 0

    /// Pass in the same engine instance the rest of the app uses (e.g. the
    /// one owned by DownloadManagerView) so downloads started here show up
    /// in the main queue too. Omit it to run the browser standalone.
    init(
        engine: MultipartDownloadEngine = MultipartDownloadEngine(partCount: 4),
        startURL: String = "",
        bottomInset: CGFloat = 0,
        onExit: (() -> Void)? = nil
    ) {
        self.bottomInset = bottomInset
        _engine = StateObject(wrappedValue: engine)
        _browserVM = StateObject(wrappedValue: BrowserViewModel(engine: engine, startURL: startURL))
        self.onExit = onExit
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Behind the status bar: the site's own top colour (BrowserTopColorSniffer.swift).
            Color(uiColor: matchSiteColor ? (browserVM.pageTopColor ?? .black) : .black)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: browserVM.pageTopColor)

            VStack(spacing: 0) {
                WebView(viewModel: browserVM, bottomInset: bottomInset)
                    .id(browserVM.activeTabIsIncognito)   // new web view per mode (data store is fixed at creation)
                    // Find on Page: one mark per match down the right edge (BrowserEnhancements.swift).
                    .overlay(alignment: .trailing) { FindOnPageMatchStrip(controller: browserVM.findOnPage) }
                    // Ends at the tab bar's top edge; InsetWebView adds no extra bottom room.
                    .overlay {
                        if !settings.hideInspector {
                            FloatingInspectorButton { browserVM.toggleInspector() }
                        }
                    }
                    .overlay(alignment: .top) {
                        if browserVM.autofillAvailable {
                            autofillPill
                                .padding(.top, 10)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: browserVM.autofillAvailable)
                    .overlay {
                        if addressFocused {
                            BrowserSuggestionsPanel(
                                engine: suggestions,
                                query: browserVM.addressText == textBeforeEdit ? "" : browserVM.addressText,
                                onSelect: selectSuggestion,
                                onFill: fillSuggestion,
                                onDismiss: { addressFocused = false }
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: addressFocused)
                    .overlay(alignment: .top) {
                        if let toast = sendToast {
                            HStack(spacing: 7) {
                                Image(systemName: toast.icon)
                                    .font(.system(size: 12, weight: .bold))
                                Text(toast.text)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                            }
                            .foregroundColor(toast.ok ? .green : .orange)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: sendToast?.text)

                // Black search line laid out under the page, flush on top of the tab bar
                // (BrowserBottomDock.swift). Address bar, reload, "…" and the toolbar live here.
                bottomDock
            }
            // The page recedes as the tab grid comes in, and returns when it closes.
            .scaleEffect(showTabs ? 0.9 : 1)
            .opacity(showTabs ? 0 : 1)
            .blur(radius: showTabs ? 6 : 0)

            // Outside the web view (which now extends under the tab bar) so it still
            // sits above the app's tab bar. Hidden while typing in the address bar.

            // New Home Screen (wallpaper, search, recent searches) on empty tabs.
            // Covers the address bar and the page; the web view stays alive underneath.
            if browserVM.showsHome {
                BrowserHomeView(
                    viewModel: browserVM,
                    bottomInset: bottomInset,
                    onShowTabs: { browserVM.captureActiveSnapshot(); showTabs = true },
                    onShowFavorites: { showBookmarks = true },
                    onShowDownloads: { showDownloads = true },
                    onShowSettings: { showSettings = true }
                )
                .scaleEffect(showTabs ? 0.9 : 1)
                .opacity(showTabs ? 0 : 1)
                .blur(radius: showTabs ? 6 : 0)
            }
        }
        .onDisappear {
            browserVM.dismissInspector()
            browserVM.saveActiveTabState()
        }
        .onChange(of: addressFocused) { _, focused in
            browserVM.isEditingAddress = focused
            if focused {
                beginEditing()
            } else {
                if !committed { browserVM.addressText = textBeforeEdit }
                suggestions.cancel()
            }
        }
        .onChange(of: browserVM.addressText) { _, text in
            guard addressFocused else { return }
            suggestions.isPrivate = browserVM.activeTabIsIncognito
            suggestions.update(query: text == textBeforeEdit ? "" : text)
        }
        // Tab switcher: an in-place overlay (not a sheet) so it can animate like Safari's.
        .overlay {
            if showTabs {
                BrowserTabsView(viewModel: browserVM, isPresented: $showTabs, bottomInset: bottomInset)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 1.06).combined(with: .opacity),
                        removal: .scale(scale: 1.06).combined(with: .opacity)
                    ))
                    .zIndex(10)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: showTabs)
        .onReceive(NotificationCenter.default.publisher(for: .openBrowserSettings)) { _ in
            showSettings = true
        }
        .sheet(isPresented: $showSettings) {
            BrowserSettingsView(viewModel: browserVM, isPresented: $showSettings)
        }
        // Reader View and Site Info (BrowserEnhancements.swift).
        .sheet(item: $browserVM.readerArticle) { article in
            ReaderSheet(article: article) { url in browserVM.open(url) }
        }
        .fullScreenCover(isPresented: $browserVM.showWatchLibrary) {
            // A source that isn't direct media (an embed page) opens in a new tab.
            WatchLibraryView { url in
                browserVM.showWatchLibrary = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { browserVM.newTab(startURL: url.absoluteString) }
            }
        }
        .sheet(isPresented: $browserVM.showSiteInfo) {
            SiteInfoSheet(viewModel: browserVM)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $browserVM.pendingScriptInstall) { pending in
            UserScriptInstallSheet(pending: pending) { browserVM.confirmScriptInstall(pending) }
                .presentationDetents([.height(330), .medium])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: browserVM.toast) { _, toast in
            if let toast { showSendToast(toast.text, icon: toast.icon, ok: toast.ok) }
        }
        .sheet(isPresented: $showDownloads) {
            BrowserCurrentDownloadsSheet(engine: engine)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationStack {
                BrowserBookmarksPage(folderID: nil) { url in
                    browserVM.open(url)
                    showBookmarks = false
                }
            }
            .preferredColorScheme(.dark)
        }
        .confirmationDialog(
            "Choose a login",
            isPresented: Binding(
                get: { !browserVM.autofillChoices.isEmpty },
                set: { if !$0 { browserVM.autofillChoices = [] } }
            ),
            titleVisibility: .visible
        ) {
            ForEach(browserVM.autofillChoices) { entry in
                Button(entry.username.isEmpty ? entry.title : entry.username) {
                    browserVM.fillLogin(entry)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Floating "Autofill Password" button, shown when a saved login matches this site.
    private var autofillPill: some View {
        Button { browserVM.beginAutofill() } label: {
            HStack(spacing: 7) {
                Image(systemName: browserVM.autofillStep == .username ? "person.fill" : "key.fill")
                    .font(.system(size: 12, weight: .bold))
                Text(browserVM.autofillStep == .username ? "Autofill Username" : "Autofill Password")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(BrowserDesign.signatureGradient)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    private func exit() {
        if let onExit = onExit {
            onExit()
        } else {
            dismiss()
        }
    }

    // MARK: More menu (Send Current Tab · Downloads · Close Browser)

    /// The active tab's page as a link the computer can open (http/https only).
    private var sendableTabURL: URL? {
        let url = browserVM.webView?.url ?? browserVM.currentURL
        return url.flatMap { ExtensionBridge.safeURL($0.absoluteString) }
    }

    /// Pushes the active tab to the paired computer (Wi-Fi first, cloud relay as fallback).
    private func sendCurrentTab() {
        guard !isSendingTab, let url = sendableTabURL else { return }
        isSendingTab = true
        let title = browserVM.webView?.title.flatMap { $0.isEmpty ? nil : $0 }
        Task { @MainActor in
            let result = await ExtensionBridge.shared.sendToPC(url, title: title)
            isSendingTab = false
            switch result {
            case .lan:
                showSendToast("Sent to computer", icon: "checkmark.circle.fill", ok: true)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .cloud:
                showSendToast("Sent via cloud relay", icon: "icloud.and.arrow.up.fill", ok: true)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed(let reason):
                showSendToast(reason, icon: "exclamationmark.triangle.fill", ok: false)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    /// Adds the active page (title + favicon + URL) to the Home Screen favorites.
    @MainActor
    private func addCurrentToHomeFavorites() {
        guard let url = sendableTabURL else { return }
        let store = HomeFavoritesStore.shared
        if store.contains(url) {
            showSendToast("Already in Home favorites", icon: "star.fill", ok: true)
        } else if store.isFull {
            showSendToast("Home favorites are full", icon: "exclamationmark.triangle.fill", ok: false)
        } else {
            store.add(title: browserVM.webView?.title ?? "", url: url, icon: browserVM.activeFavicon)
            showSendToast("Added to Home favorites", icon: "star.fill", ok: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    @MainActor
    private func showSendToast(_ text: String, icon: String, ok: Bool) {
        withAnimation { sendToast = (text, icon, ok) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation { sendToast = nil }
        }
    }

    private var activeDownloadCount: Int {
        engine.downloads.filter { d in
            switch d.state {
            case .probing, .downloading, .unsupportedFallback, .paused: return true
            case .completed, .failed: return false
            }
        }.count
    }

    /// Items of the "…" menu. The top bar (BrowserTopBarStyles.swift) draws the button itself.
    @ViewBuilder
    private var moreMenuItems: some View {
            Button { sendCurrentTab() } label: {
                Label("Send Current Tab", systemImage: "desktopcomputer.and.arrow.down")
            }
            .disabled(sendableTabURL == nil || isSendingTab)
            Button { showDownloads = true } label: {
                Label(activeDownloadCount > 0 ? "Downloads (\(activeDownloadCount))" : "Downloads",
                      systemImage: "arrow.down.circle")
            }
            Button { browserVM.startAdPicker() } label: {
                Label("Mark as Ad", systemImage: "eye.slash")
            }
            .disabled(browserVM.currentURL?.scheme?.hasPrefix("http") != true)
            Button { addCurrentToHomeFavorites() } label: {
                Label("Add to Home Favorites", systemImage: "star")
            }
            .disabled(sendableTabURL == nil)
            // GM_registerMenuCommand entries of userscripts running on this page.
            if !browserVM.userScriptCommands.isEmpty {
                Menu {
                    ForEach(browserVM.userScriptCommands) { cmd in
                        Button { browserVM.gmBridge?.run(cmd) } label: {
                            Text(cmd.name)
                            Text(cmd.scriptName)
                        }
                    }
                } label: {
                    Label("Script Commands", systemImage: "curlybraces")
                }
            }
            Divider()
            Toggle(isOn: $matchSiteColor) {
                Label("Match Site Color", systemImage: "paintpalette")
            }
            Divider()
            Button(role: .destructive) { exit() } label: {
                Label("Close Browser", systemImage: "xmark.circle")
            }
    }

    // MARK: Suggestions

    private func beginEditing() {
        textBeforeEdit = browserVM.addressText
        committed = false
        suggestions.update(query: "")
        // Select the whole address so typing replaces it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }

    private func commitTyped() {
        committed = true
        browserVM.submitAddress()
        addressFocused = false
    }

    private func selectSuggestion(_ s: BrowserSuggestion) {
        UISelectionFeedbackGenerator().selectionChanged()
        committed = true
        if let url = s.url {
            browserVM.addressText = url.absoluteString
            browserVM.open(url)
        } else {
            browserVM.addressText = s.fillText
            browserVM.submitAddress()
        }
        addressFocused = false
    }

    private func fillSuggestion(_ s: BrowserSuggestion) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        browserVM.addressText = s.fillText
    }

    // MARK: Bottom Dock

    /// Address bar + toolbar in one card at the bottom, hidden behind an arrow (BrowserBottomDock.swift).
    private var bottomDock: some View {
        BrowserBottomDock(
            viewModel: browserVM,
            focused: $addressFocused,
            hasDownloads: activeDownloadCount > 0,
            onSubmit: { commitTyped() },
            onReload: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if browserVM.isLoading { browserVM.stopLoading() } else { browserVM.reload() }
            },
            onShowTabs: {
                browserVM.captureActiveSnapshot()   // fresh thumbnail for the active card
                showTabs = true
            },
            onShowBookmarks: { showBookmarks = true },
            onShowSettings: { showSettings = true }
        ) {
            moreMenuItems
        }
    }

}

// MARK: - Multipart Download Row

/// Visualizes each of the N parallel range downloads as its own segment
/// in a single combined bar — you can see the 4 connections racing
/// independently rather than one flat aggregate percentage.
private struct MultipartDownloadRow: View {
    @ObservedObject var download: MultipartDownload
    let onTogglePause: () -> Void
    let onRemove: () -> Void
    var onRetry: () -> Void = {}

    @State private var copied = false

    private var isActive: Bool { download.state == .downloading || download.state == .unsupportedFallback }
    private var canPause: Bool { (isActive || download.state == .paused) && !download.isLocal }
    private var isRemote: Bool { ["http", "https"].contains(download.sourceURL.scheme?.lowercased() ?? "") }
    private var received: Int64 { download.parts.reduce(0) { $0 + $1.bytesReceived } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(download.suggestedFilename)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(BrowserDesign.textPrimary)
                    .lineLimit(1)

                Spacer()

                statusLabel

                if case .failed = download.state, isRemote {
                    Button(action: onRetry) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(BrowserDesign.cyan)
                            .frame(width: 22, height: 22)
                    }
                    .accessibilityLabel("Retry download")
                }

                if canPause {
                    Button(action: onTogglePause) {
                        Image(systemName: download.state == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(BrowserDesign.textSecondary)
                            .frame(width: 22, height: 22)
                    }
                }

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(BrowserDesign.textTertiary)
                        .frame(width: 22, height: 22)
                }
            }

            segmentedProgressBar

            HStack(spacing: 12) {
                stat("speedometer", isActive ? Format.speed(download.currentSpeed) : "—")
                stat("clock", isActive ? etaText(download.etaSeconds) : "—")
                stat("arrow.down.circle", sizeText)
                Spacer(minLength: 0)
                Text(percentString)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textPrimary)
            }

            if case .failed(let message) = download.state {
                Text(message)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.red)
                    .lineLimit(2)
            } else if let note = download.note {
                Label(note, systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BrowserDesign.textSecondary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                Image(systemName: isRemote ? "link" : "doc.badge.gearshape")
                    .font(.system(size: 9))
                    .foregroundColor(BrowserDesign.textTertiary)
                Text(isRemote ? download.sourceURL.absoluteString : "Created by the page (\(download.sourceURL.scheme ?? "local"))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(download.isMultipart ? "\(download.parts.count)×" : "1×")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                if isRemote {
                    Button(action: copyLink) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(copied ? .green : BrowserDesign.textSecondary)
                            .frame(width: 24, height: 22)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
        }
        .padding(12)
        .background(BrowserDesign.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(BrowserDesign.cardStroke, lineWidth: 1)
        )
        .contextMenu {
            if isRemote {
                Button { copyLink() } label: { Label("Copy Link", systemImage: "link") }
            }
            Button { UIPasteboard.general.string = download.suggestedFilename } label: {
                Label("Copy File Name", systemImage: "textformat")
            }
        }
    }

    private func copyLink() {
        UIPasteboard.general.string = download.sourceURL.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { copied = false } }
    }

    private func stat(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced))
        }
        .foregroundColor(BrowserDesign.textSecondary)
        .lineLimit(1)
    }

    private var sizeText: String {
        download.totalBytes > 0
            ? "\(Format.size(Double(received))) / \(Format.size(Double(download.totalBytes)))"
            : Format.size(Double(received))
    }

    /// m:ss, or h:mm:ss past an hour.
    private func etaText(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let t = Int(seconds)
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    private var statusLabel: some View {
        Group {
            switch download.state {
            case .probing:
                Text("PROBING").foregroundColor(BrowserDesign.textTertiary)
            case .downloading:
                Text("DOWNLOADING").foregroundColor(BrowserDesign.cyan)
            case .unsupportedFallback:
                Text("SINGLE STREAM").foregroundColor(.orange)
            case .paused:
                Text("PAUSED").foregroundColor(.yellow)
            case .completed:
                Text("DONE").foregroundColor(.green)
            case .failed:
                Text("FAILED").foregroundColor(.red)
            }
        }
        .font(.system(size: 8, weight: .bold, design: .monospaced))
    }

    private var percentString: String {
        let value: Int = Int(min(max(download.progress, 0), 1) * 100)
        return "\(value)%"
    }

    /// One colored segment per part, each sized proportionally to its
    /// byte range, filled according to that part's own progress.
    private var segmentedProgressBar: some View {
        GeometryReader { geo in
            let totalWidth: CGFloat = geo.size.width
            let gap: CGFloat = 2

            HStack(spacing: gap) {
                ForEach(download.parts) { part in
                    let widthShare: CGFloat = download.totalBytes > 0
                        ? totalWidth * CGFloat(part.rangeSize) / CGFloat(download.totalBytes)
                        : totalWidth / CGFloat(max(download.parts.count, 1))

                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(BrowserDesign.signatureGradient)
                            .frame(width: max(0, widthShare * CGFloat(part.fraction)))
                    }
                    .frame(width: max(0, widthShare - gap))
                }
            }
        }
        .frame(height: 6)
    }
}


// MARK: - Current Downloads Sheet

/// Live list of this session's downloads (opened from the 3-dots menu).
private struct BrowserCurrentDownloadsSheet: View {
    @ObservedObject var engine: MultipartDownloadEngine
    @Environment(\.dismiss) private var dismiss

    private var hasFinished: Bool {
        engine.downloads.contains { d in
            switch d.state {
            case .completed, .failed: return true
            default: return false
            }
        }
    }

    /// Closes the sheet, then asks the app to open the Library tab where the Downloads folder lives.
    private func showInFolder() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NotificationCenter.default.post(name: .showDownloadsFolder, object: nil)
        }
    }

    private var showInFolderBar: some View {
        Button(action: showInFolder) {
            Label("Show in Folder", systemImage: "folder.fill")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(BrowserDesign.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(BrowserDesign.cardFill)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(BrowserDesign.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 6)
        .background(Color.black)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("DOWNLOADS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(BrowserDesign.signatureGradient)
                    .tracking(1.2)
                Text("\(engine.downloads.count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                Spacer()
                if hasFinished {
                    Button("Clear Finished") {
                        for d in engine.downloads {
                            switch d.state {
                            case .completed, .failed: engine.remove(d)
                            default: break
                            }
                        }
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(BrowserDesign.textSecondary)
                }
                Button("Done") { dismiss() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(BrowserDesign.cyan)
                    .padding(.leading, 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if engine.downloads.isEmpty {
                Spacer()
                Text("No downloads yet")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(engine.downloads) { download in
                            MultipartDownloadRow(download: download,
                                                 onTogglePause: { engine.togglePause(download) },
                                                 onRemove: { engine.remove(download) },
                                                 onRetry: { engine.retry(download) })
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { showInFolderBar }
        .preferredColorScheme(.dark)
    }
}
