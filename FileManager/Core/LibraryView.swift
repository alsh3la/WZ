//
//  LibraryView.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//  Orbit redesign: hero header, ∞ badge with Local | Cloud switcher, glass path bar,
//  glass search + sliding filters, new rows / cards, labelled selection dock,
//  countdown undo toast, collapsing compact title. All actions and flows unchanged.
//

import SwiftUI
import QuickLook

/// Hands progress from the background worker to the main-actor transfer card.
private final class LocalProgress: Sendable {
    private let t: DriveTransfer
    init(_ t: DriveTransfer) { self.t = t }
    func total(_ n: Int64) { Task { @MainActor in t.setTotal(n) } }
    func item(_ i: Int, _ name: String) { Task { @MainActor in t.begin(name, index: i) } }
    func bytes(_ n: Int64) { Task { @MainActor in t.add(n) } }
}

/// Scroll activity, kept OUT of the folder view's state: only the floating + observes it, so a scroll
/// starting or stopping no longer re-renders (and re-sorts) the whole file list.
@MainActor
final class LibraryScrollState: ObservableObject {
    @Published private(set) var active = false
    private var idle: Task<Void, Never>?

    /// Hides at once when scrolling starts; returns only after the list has been still for a moment.
    func set(_ on: Bool) {
        idle?.cancel()
        if on { if !active { active = true }; return }
        idle = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { active = false }
        }
    }
}

private struct LibraryActionsHost: ViewModifier {
    @ObservedObject var scroll: LibraryScrollState
    let baseHidden: Bool
    let directory: URL
    let bottomInset: CGFloat
    let onNewFolder: () -> Void
    let onTerminal: () -> Void
    let reload: () -> Void
    let cloud: Bool
    let onCloudImport: () -> Void

    func body(content: Content) -> some View {
        content.libraryActions(directory: directory,
                               bottomInset: bottomInset,
                               hidden: baseHidden || scroll.active,
                               onNewFolder: onNewFolder,
                               onTerminal: onTerminal,
                               reload: reload,
                               cloud: cloud,
                               onCloudImport: onCloudImport)
    }
}

// MARK: - Root (used by MainTab)

struct LibraryView: View {
    @Binding var path: NavigationPath
    var bottomInset: CGFloat = 0
    /// The app's one player hub. The Library presents the player itself: StreamingRootView (which normally
    /// does) isn't on screen while this tab is.
    @State private var hub = StreamingHub.shared

    var body: some View {
        NavigationStack(path: $path) {
            LibraryFolderView(url: LibraryStore.documents, bottomInset: bottomInset, isRoot: true,
                              onOpen: { path.append($0) },
                              onPop: { n in path.removeLast(min(n, path.count)) },
                              onOpenDrive: { path.append($0) })
                .navigationDestination(for: DriveRoute.self) { route in
                    LibraryDriveFolderView(route: route, bottomInset: bottomInset,
                                           onOpen: { path.append($0) },
                                           onPop: { n in path.removeLast(min(n, path.count)) })
                }
                .navigationDestination(for: URL.self) { url in
                    LibraryFolderView(url: url, bottomInset: bottomInset, isRoot: false,
                                      onOpen: { path.append($0) },
                                      onPop: { n in path.removeLast(min(n, path.count)) })
                }
        }
        .environment(hub)
        .fullScreenCover(isPresented: $hub.showPlayer) {
            StreamPlayerView().environment(hub)
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }
}

// MARK: - Folder screen

struct LibraryFolderView: View {
    let url: URL
    let bottomInset: CGFloat
    let isRoot: Bool
    /// Pushes a folder onto the navigation path.
    var onOpen: ((URL) -> Void)? = nil
    /// Pops N levels off the navigation path (used by the path bar).
    var onPop: ((Int) -> Void)? = nil
    /// Pushes a Google Drive folder onto the navigation path (Cloud mode, root only).
    var onOpenDrive: ((DriveRoute) -> Void)? = nil

    // Global defaults. A folder can override them (LibraryFolderPrefs).
    @AppStorage("library.viewMode") private var defaultMode: LibraryViewMode = .list
    @AppStorage("library.sort") private var defaultSort: LibrarySort = .name
    @AppStorage("library.reversed") private var defaultReversed = false
    @State private var folderPref: LibraryFolderPref?

    @State private var entries: [LibraryEntry] = []
    @State private var query = ""
    @State private var searchFocused = false
    @State private var filter: LibraryFilter = .all
    @State private var showTerminal = false
    @State private var previewURL: URL?
    @State private var previewItems: [URL] = []
    @State private var recents: [String] = []
    @State private var editorTarget: LibraryEditorTarget?

    @State private var scrollState = LibraryScrollState()   // not observed here
    @State private var headerState = OrbitHeaderState()     // not observed here
    @State private var swiping = false
    @State private var selecting = false
    @State private var selection: Set<URL> = []
    @State private var confirmDelete = false
    @State private var externalDelete: [URL] = []   // items inside mounted folders (permanent delete, confirmed)
    @State private var moveItems: [URL] = []
    @State private var copyItems: [URL] = []
    @State private var chatFiles: [URL] = []
    @State private var infoTarget: LibraryEntry?
    @State private var fileSheet: LibraryEntry?                          // file action sheet
    @State private var pendingAction: (LibraryEntry, LibraryFileAction)?  // runs after the sheet closes
    @State private var extractItem: LibraryEntry?                        // "Extract to Folder" picker

    @State private var showCloud = false
    @State private var showStorage = false
    @State private var showTrash = false
    @State private var thunderLaunch: ThunderLaunch?   // "Organize with Thunder"
    @State private var hits: [LibrarySearchHit] = []
    @State private var searching = false
    @State private var undoItems: [LibraryTrashItem] = []
    @State private var undoToken = 0
    @State private var footprint: Int64 = 0
    @State private var childCounts: [URL: Int] = [:]
    @State private var freeBytes: Int64 = 0
    @State private var totalBytes: Int64 = 0
    @State private var wantsCloud = false

    // Device <-> Cloud (Google Drive) source switching, root only
    @State private var source: LibrarySource = .device
    @State private var contentSource: LibrarySource = .device
    @State private var rowsOut = false
    @State private var outDX: CGFloat = 0
    @State private var entranceOn = false
    @State private var entranceX: CGFloat = 0
    @State private var switchTask: Task<Void, Never>?
    @StateObject private var driveUI = DriveUI(folderID: "root")
    @ObservedObject private var drive = DriveStore.shared
    @ObservedObject private var driveRoot = DriveStore.shared.model(for: "root")
    @ObservedObject private var driveAuth = GoogleAuth.shared
    @ObservedObject private var weather = LibraryWeather.shared

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: LibraryEntry?
    @State private var renameText = ""
    @State private var errorText: String?

    // MARK: View / sort preferences

    private var mode: LibraryViewMode { folderPref?.mode ?? defaultMode }
    private var sort: LibrarySort { folderPref?.sort ?? defaultSort }
    private var reversed: Bool { folderPref?.reversed ?? defaultReversed }

    private func setPref(mode: LibraryViewMode? = nil, sort: LibrarySort? = nil, reversed: Bool? = nil) {
        if var o = folderPref {
            if let mode { o.mode = mode }
            if let sort { o.sort = sort }
            if let reversed { o.reversed = reversed }
            folderPref = o
            LibraryFolderPrefs.save(o, for: url)
        } else {
            if let mode { defaultMode = mode }
            if let sort { defaultSort = sort }
            if let reversed { defaultReversed = reversed }
        }
    }

    private var modeBinding: Binding<LibraryViewMode> { Binding(get: { mode }, set: { setPref(mode: $0) }) }
    private var sortBinding: Binding<LibrarySort> { Binding(get: { sort }, set: { setPref(sort: $0) }) }
    private var reverseBinding: Binding<Bool> { Binding(get: { reversed }, set: { setPref(reversed: $0) }) }
    private var rememberBinding: Binding<Bool> {
        Binding(get: { folderPref != nil }, set: { on in
            if on {
                let pref = LibraryFolderPref(mode: mode, sort: sort, reversed: reversed)
                folderPref = pref
                LibraryFolderPrefs.save(pref, for: url)
            } else {
                folderPref = nil
                LibraryFolderPrefs.save(nil, for: url)
            }
        })
    }

    // MARK: Derived

    private var shown: [LibraryEntry] {
        var list = entries.filter { filter.matches($0) }
        if !trimmedQuery.isEmpty {
            let q = LibraryQuery(trimmedQuery)
            list = list.filter { q.matchesName($0.name, isDirectory: $0.isDirectory) }
        }
        let ordered = list.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            switch sort {
            case .name:
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .date:
                return (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
            case .size:
                return a.size > b.size
            case .kind:
                if a.kind.rank != b.kind.rank { return a.kind.rank < b.kind.rank }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
        guard reversed else { return ordered }
        return Array(ordered.filter(\.isDirectory).reversed()) + Array(ordered.filter { !$0.isDirectory }.reversed())
    }

    private var cloudMode: Bool { isRoot && source == .cloud }
    private var showsCloudRows: Bool { isRoot && contentSource == .cloud }
    private var activeTint: Color { cloudMode ? LibraryCloudTheme.tint : LibraryTheme.accent }
    private var rowFX: LibraryRowFX { LibraryRowFX(enabled: entranceOn, fromX: entranceX, out: rowsOut, outX: outDX) }
    private var driveFX: LibraryRowFX {
        LibraryRowFX(enabled: true, fromX: entranceX == 0 ? 28 : entranceX, out: rowsOut, outX: outDX)
    }

    private var folderCount: Int { entries.filter(\.isDirectory).count }
    private var fileCount: Int { entries.count - folderCount }
    private var totalSize: Int64 { entries.reduce(0) { $0 + $1.size } }

    // MARK: Deep search

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !trimmedQuery.isEmpty && !selecting }

    private var shownHits: [LibrarySearchHit] {
        hits.filter { filter.matches(entry(for: $0)) }
    }

    private func entry(for h: LibrarySearchHit) -> LibraryEntry {
        LibraryEntry(url: h.url, isDirectory: h.isDirectory, size: h.size, modified: h.modified)
    }

    private func runSearch() async {
        if cloudMode { await drive.runSearch(trimmedQuery); return }
        let q = trimmedQuery
        guard !q.isEmpty else { hits = []; searching = false; return }
        try? await Task.sleep(for: .milliseconds(280))
        if Task.isCancelled { return }
        searching = true
        let root = url
        let job = Task.detached(priority: .userInitiated) { LibrarySearch.run(root: root, query: q) }
        let found = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if Task.isCancelled { return }
        hits = found
        searching = false
    }

    private func openHit(_ h: LibrarySearchHit) {
        searchFocused = false
        rememberSearch()
        let e = entry(for: h)
        if e.isDirectory { pushChain(to: e.url) }
        else {
            let q = h.snippet != nil ? LibraryQuery(trimmedQuery).texts.first : nil
            ensureLocal(e) { open(e, query: q) }
        }
    }

    /// Pushes every folder between here and `dir`, so Back walks up one level at a time.
    private func pushChain(to dir: URL) {
        let base = url.resolvingSymlinksInPath().path
        let target = dir.resolvingSymlinksInPath().path
        guard target.hasPrefix(base + "/") else { onOpen?(dir); return }
        var cur = url
        for comp in String(target.dropFirst(base.count + 1)).split(separator: "/") {
            cur = cur.appendingPathComponent(String(comp), isDirectory: true)
            onOpen?(cur)
        }
    }

    @ViewBuilder
    private func searchRow(_ h: LibrarySearchHit) -> some View {
        let e = entry(for: h)
        Button { openHit(h) } label: { LibrarySearchRow(entry: e, hit: h, query: trimmedQuery) }
            .buttonStyle(OrbitPressStyle(scale: 0.98))
            .contextMenu {
                if !h.relPath.isEmpty {
                    Button { pushChain(to: h.url.deletingLastPathComponent()) } label: {
                        Label("Show in Folder", systemImage: "folder")
                    }
                }
                menu(e)
            }
    }

    private var searchingRow: some View {
        HStack(spacing: 10) {
            ProgressView().tint(activeTint)
            Text("Searching names and text…").font(.subheadline).foregroundColor(LibraryTheme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    // MARK: Body

    private var showsEmptyState: Bool {
        if showsCloudRows { return false }
        if isSearching { return !searching && shownHits.isEmpty }
        return shown.isEmpty
    }

    private var fabHidden: Bool {
        if selecting || swiping || !undoItems.isEmpty || (cloudMode && driveUI.selecting) { return true }
        if driveUI.transfer != nil || driveUI.toast != nil { return true }
        return cloudMode && !driveAuth.isSignedIn
    }

    private func newFolderAction() {
        if cloudMode { driveUI.newFolderName = ""; driveUI.showNewFolder = true }
        else { newFolderName = ""; showNewFolder = true }
    }

    private var baseContent: some View {
        Group {
            if mode == .grid { gridView } else { listView }
        }
        .libraryScreenBackground()
        .overlay(alignment: .top) {
            OrbitTopFade(state: headerState)
                .frame(height: 110)
                .ignoresSafeArea(edges: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !undoItems.isEmpty { undoToast }
                if selecting { selectionBar }
                Color.clear.frame(height: bottomInset)
            }
            .animation(.snappy, value: undoItems.isEmpty)
            .animation(.snappy, value: selecting)
        }
        .overlay {
            if showsEmptyState { emptyState }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(selecting)
        .toolbar { toolbarContent }
        .onAppear {
            folderPref = LibraryFolderPrefs.load(url)
            recents = Self.loadRecents()
            reload()
            if cloudMode && isSearching { Task { await drive.runSearch(trimmedQuery) } }
        }
        .libraryLiveUpdates(url: url, reload: reload)
        .task(id: "\(query)|\(cloudMode)") { await runSearch() }
        .task(id: "\(isRoot)|\(cloudMode)|\(driveAuth.isSignedIn)") { await syncCloud() }
        .onChange(of: driveAuth.isSignedIn) { _, on in
            if on && wantsCloud { wantsCloud = false; switchSource(.cloud) }
        }
        .onChange(of: driveUI.signingIn) { _, on in
            if !on && !driveAuth.isSignedIn { wantsCloud = false }
        }
        .refreshable {
            reload()
            if cloudMode {
                await driveRoot.load(force: true)
                await drive.refreshQuota()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FileDownloaded"))) { _ in
            reload()
            if isSearching { Task { await runSearch() } }   // Thunder runs post this too
        }
        .onReceive(NotificationCenter.default.publisher(for: .blobStoreDidAddFile)) { _ in
            reload()
        }
        .quickLookPreview($previewURL, in: previewItems)
        .modifier(LibraryTextEditorCover(target: $editorTarget, onDismiss: reload))
        .modifier(LibraryActionsHost(scroll: scrollState,
                                     baseHidden: fabHidden,
                                     directory: url,
                                     bottomInset: bottomInset,
                                     onNewFolder: newFolderAction,
                                     onTerminal: { showTerminal = true },
                                     reload: reload,
                                     cloud: cloudMode,
                                     onCloudImport: { driveUI.showImporter = true }))
        .driveLayer(ui: driveUI, model: driveRoot, active: cloudMode, bottomInset: bottomInset)
    }

    private var midContent: some View {
        baseContent
        .sheet(isPresented: $showTerminal, onDismiss: reload) {
            LibraryTerminalSheet(directory: url) { showTerminal = false }
                .ignoresSafeArea()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: Binding(get: { !moveItems.isEmpty },
                                    set: { if !$0 { moveItems = [] } })) {
            LibraryMovePicker(items: moveItems, startAt: pickerStart) { items, dest in
                move(items, to: dest)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: Binding(get: { !copyItems.isEmpty },
                                    set: { if !$0 { copyItems = [] } })) {
            LibraryMovePicker(items: copyItems, startAt: pickerStart, mode: .copy) { items, dest in
                copy(items, to: dest)
            }
            .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: Binding(get: { !chatFiles.isEmpty },
                                              set: { if !$0 { chatFiles = [] } }),
                         onDismiss: reload) {
            RSChatView(onClose: { chatFiles = [] }, stagedFiles: chatFiles)
        }
        .sheet(item: $fileSheet, onDismiss: runPendingAction) { e in
            LibraryFileSheet(entry: e,
                             info: LibraryFileDetector.info(for: e.url),
                             canPreview: QLPreviewController.canPreview(e.url as NSURL),
                             driveSignedIn: driveAuth.isSignedIn) { action in
                pendingAction = (e, action)
                fileSheet = nil
            }
        }
        .sheet(item: $extractItem) { e in
            LibraryMovePicker(items: [e.url], startAt: pickerStart, mode: .extract) { _, dest in
                unzip(e, into: dest)
            }
            .presentationDetents([.large])
        }
        .sheet(item: $infoTarget) { e in
            LibraryInfoView(entry: e)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    var body: some View {
        midContent
        .sheet(isPresented: $showCloud, onDismiss: reload) {
            LibraryCloudView(directory: url, onChange: reload)
        }
        .sheet(isPresented: $showStorage, onDismiss: reload) {
            LibraryStorageView(onChange: reload)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showTrash, onDismiss: reload) {
            LibraryTrashView(onChange: reload)
                .presentationDetents([.large])
        }
        .sheet(item: $thunderLaunch, onDismiss: reload) { launch in
            ThunderHomeView(launch: launch)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: Binding(get: { renameTarget != nil },
                                              set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .alert("Error", isPresented: Binding(get: { errorText != nil },
                                             set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .confirmationDialog("Move \(selection.count) item\(selection.count == 1 ? "" : "s") to Trash?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { deleteSelected() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Permanently delete \(externalDelete.count) item\(externalDelete.count == 1 ? "" : "s")?",
                            isPresented: Binding(get: { !externalDelete.isEmpty },
                                                 set: { if !$0 { externalDelete = [] } }),
                            titleVisibility: .visible,
                            presenting: externalDelete) { items in
            Button("Delete Permanently", role: .destructive) { deleteExternal(items) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Items inside a mounted folder skip the Library Trash and can't be restored.")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            OrbitCompactTitle(state: headerState, title: titleText, tint: activeTint)
        }
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == shown.count ? "None" : "All") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    selection = selection.count == shown.count ? [] : Set(shown.map(\.url))
                }
                .fontWeight(.semibold)
                .foregroundColor(LibraryTheme.accent)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { exitSelection() }.fontWeight(.bold).foregroundColor(LibraryTheme.accent)
            }
        } else if cloudMode {
            ToolbarItem(placement: .topBarTrailing) {
                DriveToolbarMenu(ui: driveUI, mode: modeBinding, sort: sortBinding, reversed: reverseBinding)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("View", selection: modeBinding) {
                        ForEach(LibraryViewMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    Picker("Sort By", selection: sortBinding) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle(isOn: reverseBinding) { Label("Reverse Order", systemImage: "arrow.up.arrow.down") }
                    Toggle(isOn: rememberBinding) { Label("Remember for This Folder", systemImage: "pin") }
                    Divider()
                    Button { withAnimation(.smooth(duration: 0.25)) { selecting = true } } label: {
                        Label("Select", systemImage: "checkmark.circle")
                    }
                    Button { showTrash = true } label: { Label("Trash", systemImage: "trash") }
                } label: {
                    OrbitCircleIcon(symbol: "ellipsis")
                }
            }
        }
    }

    // MARK: Header

    private var titleText: String {
        if selecting { return selection.isEmpty ? "Select" : "\(selection.count) Selected" }
        if cloudMode { return "Google Drive" }
        return isRoot ? "Library" : url.lastPathComponent
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
    }

    private var heroEyebrow: String? {
        if selecting { return "Selection" }
        if !isRoot {
            if LibraryMounts.shared.isRoot(url) { return "Mounted folder" }
            let parent = url.deletingLastPathComponent()
            return parent.path == LibraryStore.documents.path ? "Library" : parent.lastPathComponent
        }
        return cloudMode ? (driveAuth.email ?? "Cloud storage") : greeting
    }

    private var showsWeather: Bool { isRoot && !cloudMode && !selecting }

    private var summaryText: String {
        if cloudMode { return drive.summary(for: driveRoot, query: trimmedQuery, includeQuota: true) }
        if isSearching {
            if searching { return "Searching names and text…" }
            let n = shownHits.count
            return "\(n) result\(n == 1 ? "" : "s") in this folder and below"
        }
        let f = "\(folderCount) folder\(folderCount == 1 ? "" : "s")"
        let d = "\(fileCount) file\(fileCount == 1 ? "" : "s")"
        return "\(f), \(d), \(ByteCountFormatter.string(fromByteCount: max(totalSize, footprint), countStyle: .file))"
    }

    private var heroMetrics: [OrbitMetric] {
        if cloudMode || isSearching || selecting { return [] }
        return [
            OrbitMetric(symbol: "folder.fill", value: "\(folderCount)", label: folderCount == 1 ? "folder" : "folders"),
            OrbitMetric(symbol: "doc.fill", value: "\(fileCount)", label: fileCount == 1 ? "file" : "files"),
            OrbitMetric(symbol: "internaldrive.fill",
                        value: ByteCountFormatter.string(fromByteCount: max(totalSize, footprint), countStyle: .file),
                        label: "")
        ]
    }

    private var pathComponents: [String] {
        if let mounted = LibraryMounts.shared.components(for: url) { return mounted }
        let base = LibraryStore.documents.path
        guard url.path.hasPrefix(base) else { return [url.lastPathComponent] }
        return url.path.dropFirst(base.count).split(separator: "/").map(String.init)
    }

    private var itemCount: Int { isSearching ? shownHits.count : shown.count }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            OrbitHero(eyebrow: heroEyebrow,
                      weatherSymbol: showsWeather ? weather.current?.symbol : nil,
                      weatherText: showsWeather ? weather.current?.text : nil,
                      title: titleText,
                      summary: summaryText,
                      metrics: heroMetrics,
                      tint: activeTint)
                .task { if isRoot { weather.refresh() } }

            if isRoot && !selecting && !isSearching {
                LibraryInfinityGauge(
                    source: source,
                    usedFraction: Double(footprint) / Double(max(footprint + freeBytes, 1)),
                    usedText: ByteCountFormatter.string(fromByteCount: footprint, countStyle: .file),
                    freeText: ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file),
                    cloudFraction: driveAuth.isSignedIn ? drive.quotaFraction : nil,
                    cloudDetail: drive.quotaDetail,
                    freeFraction: totalBytes > 0 ? Double(freeBytes) / Double(totalBytes) : nil,
                    onSelect: switchSource)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                                        removal: .opacity))
            }

            OrbitSearchBar(query: $query,
                           focused: $searchFocused,
                           prompt: cloudMode ? "Search Google Drive" : "Search names and file contents",
                           tint: activeTint,
                           mode: selecting ? nil : modeBinding,
                           onSubmit: { rememberSearch(); searchFocused = false })

            Group {
                if searchFocused && !cloudMode && !selecting { suggestionBar }
            }
            .animation(.smooth(duration: 0.25), value: searchFocused)

            if cloudMode {
                OrbitPathBar(rootSymbol: "icloud.fill", rootTitle: "Drive", components: [],
                             count: drive.visibleCount(model: driveRoot, query: trimmedQuery, filter: filter),
                             tint: LibraryCloudTheme.tint)
            } else {
                OrbitPathBar(rootSymbol: "internaldrive.fill", rootTitle: "Documents",
                             components: pathComponents, count: itemCount,
                             tint: LibraryTheme.accent, pinned: folderPref != nil, onPop: onPop)
            }

        }
        .animation(.smooth(duration: 0.35), value: isSearching)
        .animation(.smooth(duration: 0.35), value: selecting)
    }

    // MARK: Search suggestions (recent searches + extension chips)

    private static let recentsKey = "library.recentSearches"
    private static func loadRecents() -> [String] { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }

    private func rememberSearch() {
        let q = trimmedQuery
        guard !q.isEmpty, !cloudMode else { return }
        var list = recents.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        list.insert(q, at: 0)
        recents = Array(list.prefix(6))
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    private func clearRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
    }

    private var suggestedExtensions: [String] {
        var counts: [String: Int] = [:]
        for e in entries where !e.isDirectory {
            let x = e.url.pathExtension.lowercased()
            if !x.isEmpty { counts[x, default: 0] += 1 }
        }
        let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(6).map { "." + $0.key }
        let defaults = [".pdf", ".txt", ".mp4", ".mp3", ".jpg", ".zip"]
        return Array((top + defaults.filter { !top.contains($0) }).prefix(8))
    }

    private func insertSuggestion(_ term: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        let q = trimmedQuery
        if q.isEmpty { query = term }
        else if !LibraryQuery(q).exts.contains(String(term.dropFirst()).lowercased()) { query = q + " OR " + term }
    }

    private var suggestionBar: some View {
        let q = trimmedQuery
        let used = LibraryQuery(q).exts
        let exts = suggestedExtensions.filter { !used.contains(String($0.dropFirst())) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if q.isEmpty {
                    ForEach(recents, id: \.self) { r in
                        suggestionChip(r, symbol: "clock.arrow.circlepath", emphasized: true) {
                            UISelectionFeedbackGenerator().selectionChanged()
                            query = r
                        }
                        .contextMenu {
                            Button(role: .destructive) { clearRecents() } label: {
                                Label("Clear Recent Searches", systemImage: "trash")
                            }
                        }
                    }
                }
                ForEach(exts, id: \.self) { e in
                    suggestionChip(e, symbol: nil, emphasized: false) { insertSuggestion(e) }
                }
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func suggestionChip(_ title: String, symbol: String?, emphasized: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 13, weight: .semibold, design: emphasized ? .default : .monospaced))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .foregroundColor(emphasized ? .white : LibraryTheme.secondary)
            .background(Capsule().fill(emphasized ? LibraryTheme.accent.opacity(0.18) : Color.white.opacity(0.05)))
            .overlay(Capsule().strokeBorder(emphasized ? LibraryTheme.accent.opacity(0.45) : Orbit.hairline, lineWidth: 1))
        }
        .buttonStyle(OrbitPressStyle(scale: 0.94))
    }

    private var emptyState: some View {
        let emptyFolder = entries.isEmpty && !isSearching
        return OrbitEmptyState(
            symbol: emptyFolder ? "folder" : "magnifyingglass",
            title: emptyFolder ? "Empty folder" : "No matches",
            detail: isSearching ? "Searched names and text inside files"
                                : (emptyFolder ? "Tap + to add files" : "Try another filter"),
            tint: activeTint)
            .padding(.top, isRoot && !isSearching ? 470 : 330)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    // MARK: List mode

    private var listView: some View {
        List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 14, trailing: 18))

            if showsCloudRows {
                LibraryDriveRows(model: driveRoot, ui: driveUI, query: trimmedQuery, filter: filter,
                                 sort: sort, reversed: reversed, fx: driveFX, onOpen: openDrive)
            } else if isSearching {
                if searching && shownHits.isEmpty {
                    searchingRow
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(shownHits) { h in
                    searchRow(h)
                        .listRowBackground(OrbitRowSurface())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 28))
                }
            } else {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, entry in
                    let isOn = selection.contains(entry.url)
                    cell(entry) {
                        OrbitFileRow(entry: entry, subtitle: subtitle(entry), selecting: selecting, selected: isOn)
                    }
                    .libraryRowFX(rowFX, index: i)
                    .listRowBackground(OrbitRowSurface(selected: selecting && isOn).libraryRowFX(rowFX, index: i))
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 28))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { delete(entry) } label: {
                            Label("Trash", systemImage: "trash")
                        }.tint(LibraryTheme.danger)
                        Button { beginRename(entry) } label: {
                            Label("Rename", systemImage: "pencil")
                        }.tint(LibraryTheme.accent)
                    }
                    .swipeActions(edge: .leading) {
                        if isZip(entry) {
                            Button { unzip(entry) } label: { Label("Extract", systemImage: "archivebox") }
                                .tint(LibraryTheme.accent)
                        } else {
                            Button { zip(entry) } label: { Label("Zip", systemImage: "doc.zipper") }
                                .tint(LibraryTheme.tile)
                        }
                    }
                    .contextMenu { if !selecting { menu(entry) } }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, new in scrollState.set(new.isScrolling) }
        .onScrollGeometryChange(for: CGFloat.self) { g in
            g.contentOffset.y + g.contentInsets.top
        } action: { _, y in
            headerState.update(y)
        }
        // Hide the floating "+" while a row is being swiped.
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { v in
                    let horizontal = abs(v.translation.width) > abs(v.translation.height) * 1.5
                    if horizontal, !swiping { swiping = true }
                    else if !horizontal, abs(v.translation.height) > 24, swiping { swiping = false }
                }
        )
        .simultaneousGesture(TapGesture().onEnded { if swiping { swiping = false } })
        .onChange(of: entries) { _, _ in swiping = false }
    }

    // MARK: Grid mode

    private var gridView: some View {
        ScrollView(showsIndicators: false) {
            header.padding(.horizontal, 18).padding(.top, 4)
            if showsCloudRows {
                LibraryDriveGrid(model: driveRoot, ui: driveUI, query: trimmedQuery, filter: filter,
                                 sort: sort, reversed: reversed, fx: driveFX, onOpen: openDrive)
                    .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
            } else if isSearching {
                LazyVStack(spacing: 10) {
                    if searching && shownHits.isEmpty { searchingRow }
                    ForEach(shownHits) { h in
                        searchRow(h)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .background(OrbitRowSurface().padding(.horizontal, -14).padding(.vertical, -3))
                    }
                }
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                          spacing: 20) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, entry in
                        cell(entry) {
                            OrbitFileCard(entry: entry, subtitle: subtitle(entry), selecting: selecting,
                                          selected: selection.contains(entry.url))
                        }
                        .contextMenu { if !selecting { menu(entry) } }
                        .libraryRowFX(rowFX, index: i)
                    }
                }
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, new in scrollState.set(new.isScrolling) }
        .onScrollGeometryChange(for: CGFloat.self) { g in
            g.contentOffset.y + g.contentInsets.top
        } action: { _, y in
            headerState.update(y)
        }
    }

    // MARK: Shared cell / helpers

    @ViewBuilder
    private func cell<Content: View>(_ e: LibraryEntry, @ViewBuilder _ content: () -> Content) -> some View {
        if selecting {
            Button { toggle(e) } label: { content() }.buttonStyle(OrbitPressStyle(scale: 0.98))
        } else if e.isDirectory, let onOpen {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpen(e.url)
            } label: { content() }.buttonStyle(OrbitPressStyle(scale: 0.98))
        } else if e.isDirectory {
            NavigationLink(value: e.url) { content() }.buttonStyle(OrbitPressStyle(scale: 0.98))
        } else {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                ensureLocal(e) {
                    if LibraryFileType.quick(e.url) == .video { playVideo(e) } else { fileSheet = e }
                }
            } label: { content() }.buttonStyle(OrbitPressStyle(scale: 0.98))
        }
    }

    /// Smart open: audio → Music tab; real text → editor; anything Quick Look can show → Quick Look;
    /// otherwise the action sheet. Detection sniffs content, so binaries never land in the editor.
    private func open(_ e: LibraryEntry, query: String? = nil) {
        let info = LibraryFileDetector.info(for: e.url)
        if info.type == .audio { playInMusicTab(e); return }
        if info.type == .video { playVideo(e); return }
        if info.prefersEditor || (query != nil && info.isText) { openEditor(e, query: query); return }
        if QLPreviewController.canPreview(e.url as NSURL) { preview(e); return }
        if info.isText { openEditor(e, query: query); return }
        fileSheet = e
    }

    private func preview(_ e: LibraryEntry) {
        let pool: [LibraryEntry] = isSearching ? shownHits.map(entry(for:)) : shown
        let urls = pool.filter { !$0.isDirectory && $0.kind != .audio && QLPreviewController.canPreview($0.url as NSURL) }
            .map(\.url)
        previewItems = urls.contains(e.url) ? urls : [e.url]
        previewURL = e.url
    }

    private func playInMusicTab(_ e: LibraryEntry) {
        var queue = shown.filter { $0.kind == .audio }.map(\.url)
        if !queue.contains(e.url) { queue = [e.url] }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        NotificationCenter.default.post(name: .playInMusicTab, object: nil,
                                        userInfo: ["url": e.url, "queue": queue])
    }

    /// Opens a video (mkv, mp4, avi…) in Grim's player, the same call Downloads makes.
    private func playVideo(_ e: LibraryEntry) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let id = LocalMediaPlayback.episodeID(for: e.url)
        let title = e.url.deletingPathExtension().lastPathComponent
        let episode = Episode(id: id, mediaID: id, type: "movie", title: title, season: 0, number: 0,
                              thumbnail: nil, overview: nil)
        let detail = MediaDetail(itemID: id, type: "movie", name: title, overview: "",
                                 poster: nil, background: nil, genres: [], releaseInfo: nil,
                                 episodes: [episode], addonID: LocalMediaPlayback.scope)
        // Scrubbed a moment ago on the card: start from that frame (LibraryVideoScrub.swift).
        StreamingHub.shared.play(episode, in: detail, startAt: LibraryScrubMemory.take(e.url))
    }

    private func openEditor(_ e: LibraryEntry, query: String? = nil) {
        guard LibraryFileDetector.info(for: e.url).isText else {
            errorText = "\"\(e.name)\" isn't a text file, so it can't be opened in the editor."
            return
        }
        guard e.size <= LibraryEntry.maxEditableSize else {
            errorText = "\"\(e.name)\" is too large to edit (limit \(ByteCountFormatter.string(fromByteCount: LibraryEntry.maxEditableSize, countStyle: .file)))."
            return
        }
        editorTarget = LibraryEditorTarget(url: e.url, query: query)
    }

    private func subtitle(_ e: LibraryEntry) -> String {
        if e.isDirectory && LibraryMounts.isListFolder(e.url) {
            let n = LibraryMounts.shared.mountedURLs().count
            return n == 0 ? "No mounted folders" : "\(n) mounted folder\(n == 1 ? "" : "s")"
        }
        var parts: [String] = []
        if e.isDirectory && LibraryMounts.shared.isRoot(e.url) {
            parts.append(LibraryMounts.shared.isResolved(e.url) ? "Mounted" : "Mounted · unavailable")
        }
        if e.isDirectory, let n = childCounts[e.url] { parts.append("\(n) item\(n == 1 ? "" : "s")") }
        if !e.isDirectory { parts.append(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) }
        if let m = e.modified { parts.append(m.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? "Folder" : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func menu(_ entry: LibraryEntry) -> some View {
        if LibraryMounts.isListFolder(entry.url) {
            Button { infoTarget = entry } label: { Label("Info", systemImage: "info.circle") }
        } else if LibraryMounts.shared.isRoot(entry.url) {
            mountMenu(entry)
        } else {
            standardMenu(entry)
        }
    }

    @ViewBuilder
    private func standardMenu(_ entry: LibraryEntry) -> some View {
        if !entry.isDirectory {
            let info = LibraryFileDetector.info(for: entry.url)
            if info.type == .video {
                Button { ensureLocal(entry) { playVideo(entry) } } label: { Label("Play", systemImage: "play.fill") }
            }
            if info.isText {
                Button { openEditor(entry) } label: { Label("Open in Editor", systemImage: "square.and.pencil") }
            }
            if QLPreviewController.canPreview(entry.url as NSURL) {
                Button { preview(entry) } label: { Label("Quick Look", systemImage: "eye") }
            }
            if info.isZip {
                Button { unzip(entry) } label: { Label("Extract", systemImage: "archivebox") }
                Button { extractItem = entry } label: { Label("Extract to Folder…", systemImage: "folder.badge.plus") }
            }
        }
        ShareLink(item: entry.url)
        if !entry.isDirectory {
            Button { chatFiles = [entry.url] } label: {
                Label("Send via RS Chat", systemImage: "bubble.left.and.bubble.right")
            }
        }
        if driveAuth.isSignedIn {
            Button { driveUI.uploadRequest = DriveUploadRequest(urls: [entry.url]) } label: {
                Label("Upload to Drive…", systemImage: "icloud.and.arrow.up")
            }
        }
        Button { withAnimation(.smooth(duration: 0.25)) { selecting = true; selection = [entry.url] } } label: {
            Label("Select", systemImage: "checkmark.circle")
        }
        Button { organizeWithThunder([entry.url]) } label: { Label("Organize with Thunder", systemImage: "bolt.fill") }
        Divider()
        Button { zip(entry) } label: { Label("Zip", systemImage: "doc.zipper") }
        Button { duplicate(entry) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { beginRename(entry) } label: { Label("Rename", systemImage: "pencil") }
        Button { moveItems = [entry.url] } label: { Label("Move…", systemImage: "folder") }
        Button { copyItems = [entry.url] } label: { Label("Copy to…", systemImage: "doc.on.doc") }
        Button { infoTarget = entry } label: { Label("Info", systemImage: "info.circle") }
        Divider()
        Button(role: .destructive) { delete(entry) } label: { Label("Move to Trash", systemImage: "trash") }
    }

    // MARK: Mounted folders (Files app, no copy)

    @ViewBuilder
    private func mountMenu(_ entry: LibraryEntry) -> some View {
        Button { infoTarget = entry } label: { Label("Info", systemImage: "info.circle") }
        Button(role: .destructive) { unmount([entry.url]) } label: {
            Label("Unmount (files stay in place)", systemImage: "eject")
        }
    }

    /// Move / Copy pickers browse the Library tree, never the outside folder a mount points to.
    private var pickerStart: URL { LibraryMounts.shared.contains(url) ? LibraryStore.documents : url }

    /// Removes the bookmark only. The folder and its files are untouched.
    private func unmount(_ urls: [URL]) {
        LibraryMounts.shared.remove(urls)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        driveUI.flash(DriveToast(kind: .success, title: "Unmounted",
                                 detail: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) folders"))
        reload()
    }

    private func deleteExternal(_ urls: [URL]) {
        externalDelete = []
        Task {
            let err = await Task.detached(priority: .userInitiated) { LibraryMounts.delete(urls) }.value
            if let err { errorText = err } else { ThunderEventBus.shared.post(.deleted(urls)) }
            hits.removeAll { h in urls.contains(h.url) }
            reload()
        }
    }

    /// A file in a mounted folder may exist only in the cloud (iCloud Drive, Dropbox…): fetch it, then continue.
    private func ensureLocal(_ e: LibraryEntry, then action: @escaping () -> Void) {
        guard !e.isDirectory, LibraryMounts.shared.contains(e.url), !LibraryMounts.isLocal(e.url) else {
            action()
            return
        }
        guard driveUI.transfer == nil else { errorText = "Wait for the current transfer to finish."; return }
        let t = DriveTransfer(verb: "Downloading", count: 1)
        t.tint = LibraryTheme.accent
        t.begin(e.name, index: 1)
        driveUI.transfer = t
        let target = e.url
        t.task = Task {
            let err = await Task.detached(priority: .userInitiated) { LibraryMounts.download(target) }.value
            driveUI.transfer = nil
            if t.cancelling { return }
            if let err { errorText = err; return }
            reload()
            action()
        }
    }

    // MARK: Selection

    private var selectionBar: some View {
        HStack(spacing: 6) {
            ShareLink(items: Array(selection)) { OrbitDockItem(symbol: "square.and.arrow.up", title: "Share") }
                .accessibilityLabel("Share")
            Button { moveItems = Array(selection) } label: { OrbitDockItem(symbol: "folder", title: "Move") }
            Button { copyItems = Array(selection) } label: { OrbitDockItem(symbol: "doc.on.doc", title: "Copy") }
            Button { zipSelected() } label: { OrbitDockItem(symbol: "doc.zipper", title: "Zip") }
            Button { organizeWithThunder(Array(selection)) } label: {
                OrbitDockItem(symbol: "bolt.fill", title: "Thunder", color: ThunderTokens.warning)
            }
            .accessibilityLabel("Organize with Thunder")
            if driveAuth.isSignedIn {
                Button {
                    driveUI.uploadRequest = DriveUploadRequest(urls: Array(selection))
                    exitSelection()
                } label: {
                    OrbitDockItem(symbol: "icloud.and.arrow.up", title: "Drive", color: LibraryCloudTheme.tint)
                }
            }
            Button(role: .destructive) { confirmDelete = true } label: {
                OrbitDockItem(symbol: "trash", title: "Delete", color: LibraryTheme.danger)
            }
        }
        .buttonStyle(OrbitPressStyle(scale: 0.9))
        .padding(6)
        .orbitGlass(corner: 26)
        .opacity(selection.isEmpty ? 0.5 : 1)
        .disabled(selection.isEmpty)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func toggle(_ e: LibraryEntry) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selection.contains(e.url) { selection.remove(e.url) } else { selection.insert(e.url) }
    }

    private func exitSelection() {
        withAnimation(.smooth(duration: 0.25)) { selecting = false; selection = [] }
    }

    private func zipSelected() {
        let items = Array(selection)
        guard !items.isEmpty else { return }
        let name = items.count == 1 ? items[0].deletingPathExtension().lastPathComponent : "Archive"
        let dest = LibraryStore.uniqueURL(url.appendingPathComponent(name + ".zip"))
        exitSelection()
        runLocal("Zipping", label: dest.lastPathComponent, done: "Zipped", detail: dest.lastPathComponent,
                 outputs: [dest]) { _ in try LibraryZip.zip(items: items, to: dest) }
    }

    private func deleteSelected() {
        let urls = Array(selection)
        exitSelection()
        moveToTrash(urls)
    }

    /// Opens Thunder on the rule picker, limited to these items.
    private func organizeWithThunder(_ items: [URL]) {
        guard !items.isEmpty else { return }
        if selecting { exitSelection() }
        thunderLaunch = ThunderLaunch(folder: url, selection: items, organizeSelection: true)
    }

    // MARK: Actions

    private func reload() {
        entries = LibraryStore.entries(in: url, isRoot: isRoot)
        let dir = url
        let dirs = entries.filter(\.isDirectory).map(\.url)
        Task {
            let size = await Task.detached(priority: .utility) {
                LibraryMounts.shared.contains(dir) ? 0 : LibraryStore.footprint(of: dir)
            }.value
            let counts = await Task.detached(priority: .utility) { LibraryStore.childCounts(dirs) }.value
            footprint = size
            childCounts = counts
        }
        if isRoot {
            Task.detached(priority: .background) { LibraryTrash.purgeExpired() }
            LibraryFolderPrefs.prune()
            Task {
                freeBytes = await Task.detached(priority: .utility) { LibraryStore.freeSpace() }.value
                totalBytes = await Task.detached(priority: .utility) { LibraryStore.totalSpace() }.value
            }
        }
        selection = selection.filter { s in entries.contains { $0.url == s } }
    }

    // MARK: Local <-> Cloud

    /// ∞ badge / switcher tap. Badge + header react at once; the rows slide out, swap, and stagger back in.
    private func switchSource(_ new: LibrarySource) {
        guard !selecting else { return }
        if new == .cloud && !driveAuth.isSignedIn {
            wantsCloud = true
            driveUI.signIn()
            return
        }
        if new == source {
            if new == .device { showStorage = true }   // tapping the active Local side opens Storage
            return
        }
        outDX = new == .cloud ? -44 : 44
        withAnimation(.smooth(duration: 0.45)) { source = new }
        withAnimation(.easeIn(duration: 0.18)) { rowsOut = true }
        switchTask?.cancel()
        switchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled else { return }
            entranceX = -outDX
            entranceOn = true
            withAnimation(.smooth(duration: 0.4)) { contentSource = new; rowsOut = false }
            try? await Task.sleep(for: .milliseconds(900))
            entranceOn = false
        }
    }

    private func syncCloud() async {
        guard isRoot, driveAuth.isSignedIn else { return }
        if source == .cloud { await driveRoot.load() }
        await drive.refreshQuota()
    }

    private func openDrive(_ item: DriveItem) {
        if item.isFolder {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onOpenDrive?(DriveRoute(trail: [DriveCrumb(id: item.id, name: item.name)]))
        } else if item.downloadable {
            driveUI.download(item)
        }
    }

    private func beginRename(_ e: LibraryEntry) {
        if LibraryMounts.shared.isRoot(e.url) { errorText = "Rename mounted folders in the Files app."; return }
        if LibraryMounts.isListFolder(e.url) { errorText = "The Mount folder can't be renamed."; return }
        renameTarget = e; renameText = e.name
    }

    // MARK: Zip / Unzip

    private func isZip(_ e: LibraryEntry) -> Bool {
        !e.isDirectory && LibraryFileType.zipLike.contains(e.url.pathExtension.lowercased())
    }

    private func zip(_ e: LibraryEntry) {
        let base = e.isDirectory ? e.name : e.url.deletingPathExtension().lastPathComponent
        let dest = LibraryStore.uniqueURL(url.appendingPathComponent(base + ".zip"))
        let source = e.url
        runLocal("Zipping", label: dest.lastPathComponent, done: "Zipped", detail: dest.lastPathComponent,
                 outputs: [dest]) { _ in try LibraryZip.zip(items: [source], to: dest) }
    }

    /// Extracts next to the archive, or into `into`. `deleteSource` moves the archive to Trash afterwards.
    private func unzip(_ e: LibraryEntry, into dir: URL? = nil, deleteSource: Bool = false) {
        let base = e.url.deletingPathExtension().lastPathComponent
        let dest = LibraryStore.uniqueURL((dir ?? url).appendingPathComponent(base, isDirectory: true))
        let source = e.url
        runLocal("Extracting", label: e.name, done: deleteSource ? "Extracted · archive in Trash" : "Extracted",
                 detail: dest.lastPathComponent, outputs: [dest]) { _ in
            try LibraryZip.unzip(source, to: dest)
            try Task.checkCancellation()
            if deleteSource { _ = try LibraryTrash.trash(source) }
        }
    }

    // MARK: File sheet actions

    private func runPendingAction() {
        guard let pending = pendingAction else { return }
        pendingAction = nil
        let (e, action) = pending
        switch action {
        case .edit:          openEditor(e)
        case .view:          preview(e)
        case .play:          if LibraryFileType.quick(e.url) == .video { playVideo(e) } else { playInMusicTab(e) }
        case .extract:       unzip(e)
        case .extractTo:     extractItem = e
        case .extractDelete: unzip(e, deleteSource: true)
        case .zip:           zip(e)
        case .upload:        driveUI.uploadRequest = DriveUploadRequest(urls: [e.url])
        case .chat:          chatFiles = [e.url]
        case .move:          moveItems = [e.url]
        case .copy:          copyItems = [e.url]
        case .duplicate:     duplicate(e)
        case .rename:        beginRename(e)
        case .info:          infoTarget = e
        case .trash:         delete(e)
        }
    }

    nonisolated private static func byteSize(_ url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        return v?.isDirectory == true ? LibraryStore.footprint(of: url) : Int64(v?.fileSize ?? 0)
    }

    /// Non-blocking local work: the Drive-style card at the bottom (progress + Cancel), then a result toast.
    private func runLocal(_ verb: String, label: String, done: String, detail: String? = nil,
                          count: Int = 1, outputs: [URL] = [],
                          work: @escaping @Sendable (LocalProgress) throws -> Void) {
        guard driveUI.transfer == nil else { errorText = "Wait for the current transfer to finish."; return }
        let t = DriveTransfer(verb: verb, count: count)
        t.tint = LibraryTheme.accent
        t.begin(label, index: 1)
        driveUI.transfer = t
        let progress = LocalProgress(t)
        t.task = Task {
            var failure: Error?
            do {
                let job = Task.detached(priority: .userInitiated) { try work(progress) }
                try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            } catch { failure = error }
            driveUI.transfer = nil
            if t.cancelling || (failure.map(DriveStore.isCancel) ?? false) {
                if failure == nil { for o in outputs { try? FileManager.default.removeItem(at: o) } }
                driveUI.flash(DriveToast(kind: .cancelled, title: "\(verb) cancelled"))
            } else if let failure {
                errorText = failure.localizedDescription
            } else {
                driveUI.flash(DriveToast(kind: .success, title: done, detail: detail))
            }
            reload()
        }
    }

    private func duplicate(_ e: LibraryEntry) {
        let dest = LibraryStore.uniqueURL(e.url.deletingLastPathComponent()
            .appendingPathComponent(e.name, isDirectory: e.isDirectory))
        let source = e.url
        runLocal("Duplicating", label: e.name, done: "Duplicated", detail: dest.lastPathComponent,
                 outputs: [dest]) { _ in try FileManager.default.copyItem(at: source, to: dest) }
    }

    private func move(_ requested: [URL], to destDir: URL) {
        // a mount root and the Mount list folder can't be moved
        let items = requested.filter { !LibraryMounts.shared.isRoot($0) && !LibraryMounts.isListFolder($0) }
        let destPath = destDir.resolvingSymlinksInPath().path
        let pairs: [(URL, URL)] = items.compactMap { src in
            guard src.deletingLastPathComponent().resolvingSymlinksInPath().path != destPath else { return nil }
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let dst = LibraryStore.uniqueURL(
                destDir.appendingPathComponent(src.lastPathComponent, isDirectory: isDir))
            return (src, dst)
        }
        if selecting { exitSelection() }
        guard !pairs.isEmpty else { return }
        runLocal("Moving", label: pairs[0].0.lastPathComponent, done: "Moved",
                 detail: pairs.count == 1 ? pairs[0].1.lastPathComponent : "\(pairs.count) items",
                 count: pairs.count) { p in
            for (i, pair) in pairs.enumerated() {
                try Task.checkCancellation()
                p.item(i + 1, pair.0.lastPathComponent)
                try FileManager.default.moveItem(at: pair.0, to: pair.1)
            }
            ThunderEventBus.shared.post(.moved(from: pairs.map(\.0), to: destDir))
        }
    }

    private func copy(_ items: [URL], to destDir: URL) {
        let pairs: [(URL, URL)] = items.map { src in
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let dst = LibraryStore.uniqueURL(destDir.appendingPathComponent(src.lastPathComponent, isDirectory: isDir))
            return (src, dst)
        }
        if selecting { exitSelection() }
        guard !pairs.isEmpty else { return }
        runLocal("Copying", label: pairs[0].0.lastPathComponent, done: "Copied",
                 detail: pairs.count == 1 ? pairs[0].1.lastPathComponent : "\(pairs.count) items",
                 count: pairs.count) { p in
            let sizes = pairs.count > 1 ? pairs.map { Self.byteSize($0.0) } : []
            if !sizes.isEmpty { p.total(sizes.reduce(0, +)) }
            for (i, pair) in pairs.enumerated() {
                try Task.checkCancellation()
                p.item(i + 1, pair.0.lastPathComponent)
                try FileManager.default.copyItem(at: pair.0, to: pair.1)
                if !sizes.isEmpty { p.bytes(sizes[i]) }
            }
        }
    }

    private func delete(_ e: LibraryEntry) { moveToTrash([e.url]) }

    /// Soft delete: items go to Documents/.Trash and can be undone for a few seconds (or restored from Trash).
    private func moveToTrash(_ requested: [URL]) {
        // Mounted folders are never trashed: a mount root is only unmounted, and items inside a mount are
        // deleted in place after a confirmation (moving them into Documents/.Trash would copy them).
        let mounts = LibraryMounts.shared
        let roots = requested.filter { mounts.isRoot($0) }
        let external = requested.filter { !mounts.isRoot($0) && mounts.contains($0) }
        let listBlocked = mounts.hasMounts && requested.contains { LibraryMounts.isListFolder($0) }
        let urls = requested.filter { !mounts.contains($0) && !(listBlocked && LibraryMounts.isListFolder($0)) }
        if listBlocked { errorText = "Unmount every folder in “Mount” before deleting it." }
        if !roots.isEmpty { unmount(roots) }
        if !external.isEmpty { externalDelete = external }
        var done: [LibraryTrashItem] = []
        for u in urls {
            do { done.append(try LibraryTrash.trash(u)) }
            catch { errorText = error.localizedDescription }
        }
        hits.removeAll { h in urls.contains(h.url) }
        reload()
        guard !done.isEmpty else { return }
        ThunderEventBus.shared.post(.deleted(urls))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        undoItems = done
        undoToken += 1
        let token = undoToken
        Task {
            try? await Task.sleep(for: .seconds(5))
            if undoToken == token { undoItems = [] }
        }
    }

    private func undoTrash() {
        for item in undoItems {
            do { try LibraryTrash.restore(item) }
            catch { errorText = error.localizedDescription }
        }
        undoItems = []
        reload()
        if isSearching { Task { await runSearch() } }
    }

    private var undoToast: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(LibraryTheme.accent.opacity(0.16))
                OrbitCountdownRing(seconds: 5, tint: LibraryTheme.accent)
                    .padding(1.5)
                    .id(undoToken)
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(LibraryTheme.accentSoft)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(undoItems.count == 1 ? "Moved to Trash" : "Moved \(undoItems.count) items to Trash")
                    .font(.system(size: 15, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                if undoItems.count == 1 {
                    Text(undoItems[0].name)
                        .font(.system(size: 12, weight: .medium)).foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button { undoTrash() } label: {
                Text("Undo")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(Capsule().fill(LibraryTheme.accent.opacity(0.85)))
            }
            .buttonStyle(OrbitPressStyle(scale: 0.92))
            Button { undoItems = [] } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(LibraryTheme.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .orbitGlass(corner: 24)
        .padding(.horizontal, 16).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        do {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(name),
                                                    withIntermediateDirectories: false)
            ThunderEventBus.shared.post(.created([url.appendingPathComponent(name, isDirectory: true)]))
            reload()
        } catch { errorText = error.localizedDescription }
    }

    private func rename() {
        guard let t = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !name.isEmpty, !name.contains("/"), name != t.name else { return }
        do {
            try FileManager.default.moveItem(at: t.url,
                                             to: t.url.deletingLastPathComponent().appendingPathComponent(name))
            reload()
        } catch { errorText = error.localizedDescription }
    }
}
