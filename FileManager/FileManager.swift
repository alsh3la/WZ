//
//  FileManager.swift
//  Library tab: Documents browser + mini terminal.
//
//  The types are named Library* on purpose — a type called `FileManager`
//  would shadow Foundation's.
//

import SwiftUI
import QuickLook
import ImageIO

// MARK: - Kind

enum LibraryKind {
    case folder, video, audio, subtitle, image, text, model, archive, other

    var icon: String {
        switch self {
        case .folder:   return "folder.fill"
        case .video:    return "film"
        case .audio:    return "music.note"
        case .subtitle: return "captions.bubble"
        case .image:    return "photo"
        case .text:     return "doc.text"
        case .model:    return "cpu"
        case .archive:  return "doc.zipper"
        case .other:    return "doc"
        }
    }

    var tint: Color {
        switch self {
        case .folder, .other: return LibraryTheme.accentSoft
        case .video:          return Color(hex: 0xF5B461)
        case .audio:          return Color(hex: 0xFF7A9C)
        case .image:          return Color(hex: 0x46D6B4)
        case .subtitle, .text: return Color(hex: 0xA98BFF)
        case .archive:        return Color(hex: 0xE6C35C)
        case .model:          return Color(hex: 0x63D3FF)
        }
    }

    /// Icon tile background: the theme tile for folders, a soft wash of the kind colour otherwise.
    var tileFill: Color {
        (self == .folder || self == .other) ? LibraryTheme.tile : tint.opacity(0.16)
    }

    var rank: Int {
        switch self {
        case .folder: return 0
        case .video: return 1
        case .audio: return 2
        case .image: return 3
        case .subtitle: return 4
        case .text: return 5
        case .archive: return 6
        case .model: return 7
        case .other: return 8
        }
    }
}

// MARK: - Model

struct LibraryEntry: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modified: Date?

    var id: URL { url }
    var name: String { url.lastPathComponent }

    var kind: LibraryKind {
        if isDirectory { return .folder }
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mkv", "avi", "mov":      return .video
        case "mp3", "m4a", "flac", "wav", "aac":     return .audio
        case "srt", "vtt", "ass", "ssa", "lrc":      return .subtitle
        case "jpg", "jpeg", "png", "heic", "gif":    return .image
        case "txt", "md", "json", "log":             return .text
        case "gguf":                                 return .model
        case "zip":                                  return .archive
        default:                                     return .other
        }
    }

    var icon: String { kind.icon }

    /// Largest file the built-in editor will load (it reads the whole file into memory).
    static let maxEditableSize: Int64 = 5 * 1024 * 1024

    /// Plain-text files that open in the built-in editor (TextEditorViewController.swift)
    /// when tapped; everything else keeps using Quick Look.
    static let editableExtensions: Set<String> = [
        "txt", "md", "json", "log", "csv", "xml", "plist", "yml", "yaml", "toml", "ini", "conf",
        "srt", "vtt", "ass", "ssa", "lrc",
        "swift", "js", "ts", "css", "html", "py", "sh", "c", "h", "m", "cpp", "java", "gpc"
    ]

    var isEditableText: Bool {
        !isDirectory && Self.editableExtensions.contains(url.pathExtension.lowercased())
    }
}

extension LibraryEntry {
    /// Folders cycle through a small palette (stable per name); index 0 follows the Accent Theme.
    private static let folderTints: [Color] = [
        LibraryTheme.accentSoft, Color(hex: 0x46D6B4), Color(hex: 0xF5B461), Color(hex: 0xA98BFF), Color(hex: 0xFF7A9C)
    ]
    private var folderIndex: Int {
        name.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % Self.folderTints.count }
    }
    var tint: Color { kind == .folder ? Self.folderTints[folderIndex] : kind.tint }
    var tileFill: Color {
        guard kind == .folder else { return kind.tileFill }
        return folderIndex == 0 ? LibraryTheme.tile : Self.folderTints[folderIndex].opacity(0.16)
    }
}

/// Identifiable wrapper so `fullScreenCover(item:)` can present the editor for a file.
private struct LibraryEditorTarget: Identifiable {
    let url: URL
    var query: String? = nil      // opens the editor already searching, at the first match
    var id: URL { url }
}

/// Presents NoteControllerView (the text editor) full-screen over the whole app,
/// including the floating tab bar, inside its own NavigationStack.
private struct LibraryTextEditorCover: ViewModifier {
    @Binding var target: LibraryEditorTarget?
    var onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $target, onDismiss: onDismiss) { target in
            NavigationStack {
                NoteControllerView(fileURL: target.url, initialSearchQuery: target.query)
            }
            .preferredColorScheme(.dark)
            .tint(LibraryTheme.accent)
        }
    }
}

enum LibraryStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// "name.ext" -> "name 2.ext" -> "name 3.ext" … until free.
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func entries(in dir: URL) -> [LibraryEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return LibraryEntry(url: u,
                                isDirectory: v?.isDirectory ?? false,
                                size: Int64(v?.fileSize ?? 0),
                                modified: v?.contentModificationDate)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - View options

enum LibraryViewMode: String, Codable, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var title: String { self == .list ? "List" : "Grid" }
    var icon: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

enum LibrarySort: String, Codable, CaseIterable, Identifiable {
    case name, date, size, kind
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return "Name"
        case .date: return "Date Modified"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, folders, video, audio, images, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .folders: return "Folders"
        case .video: return "Video"
        case .audio: return "Audio"
        case .images: return "Images"
        case .other: return "Other"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.stack"
        case .folders: return "folder.fill"
        case .video: return "film"
        case .audio: return "music.note"
        case .images: return "photo"
        case .other: return "doc"
        }
    }

    func matches(_ e: LibraryEntry) -> Bool {
        switch self {
        case .all:     return true
        case .folders: return e.kind == .folder
        case .video:   return e.kind == .video
        case .audio:   return e.kind == .audio
        case .images:  return e.kind == .image
        case .other:   return ![.folder, .video, .audio, .image].contains(e.kind)
        }
    }
}

// MARK: - Thumbnails

enum LibraryThumb {
    nonisolated(unsafe) private static let cache = NSCache<NSURL, UIImage>()

    static func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        if let c = cache.object(forKey: url as NSURL) { return c }
        let px = Int(maxPixel)
        let img = await Task.detached(priority: .utility) { make(url, px) }.value
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }

    nonisolated private static func make(_ url: URL, _ maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct LibraryTile: View {
    let entry: LibraryEntry
    var side: CGFloat? = nil          // nil = fills available width, square
    var iconSize: CGFloat = 18
    var corner: CGFloat = 10

    @State private var thumb: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Group {
            if let side {
                Color.clear.frame(width: side, height: side)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
        }
        .overlay {
            ZStack {
                entry.tileFill
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                    if entry.kind == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(7)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                } else {
                    Image(systemName: entry.icon)
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundColor(entry.tint)
                }
            }
        }
        .clipShape(shape)
        .task(id: entry.url) {
            if entry.kind == .image {
                thumb = await LibraryThumb.load(entry.url, maxPixel: 360)
            } else if LibraryMediaThumb.supports(entry.url) {
                thumb = await LibraryMediaThumb.load(entry.url, maxPixel: 360)
            }
        }
    }
}

// MARK: - Background (custom image from Settings)

/// Uses the custom background image chosen in Settings > Appearance when
/// "Show on File Manager" is on; otherwise the normal Library background.
struct LibraryScreenBackground: ViewModifier {
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @AppStorage("settings.showBackgroundOnFileManager") private var showOnFileManager = true

    func body(content: Content) -> some View {
        if showOnFileManager, let image = settingsStore.backgroundImage {
            // Cards and rows turn slightly see-through so the image shows behind them.
            content
                .environment(\.libraryCardOpacity, 0.72)
                .background { AppHeaderTheme.backgroundView(image: image) }
        } else {
            content.background {
                ZStack {
                    LibraryBackground()
                    RadialGradient(colors: [LibraryTheme.accent.opacity(0.22), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 380)
                }
                .ignoresSafeArea()
            }
        }
    }
}

extension View {
    func libraryScreenBackground() -> some View { modifier(LibraryScreenBackground()) }
}

// MARK: - Root (used by MainTab)

struct LibraryView: View {
    @Binding var path: NavigationPath
    var bottomInset: CGFloat = 0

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
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }
}

// MARK: - Folder screen

struct LibraryFolderView: View {
    let url: URL
    let bottomInset: CGFloat
    let isRoot: Bool
    /// Pushes a folder onto the navigation path. Folders open through this
    /// plain Button (same mechanism files use for preview) instead of a
    /// hidden NavigationLink, which the List-level tap/drag gestures were
    /// swallowing.
    var onOpen: ((URL) -> Void)? = nil
    /// Pops N levels off the navigation path (used by the tappable breadcrumb).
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
    @State private var filter: LibraryFilter = .all
    @State private var showTerminal = false
    @State private var previewURL: URL?
    @State private var editorTarget: LibraryEditorTarget?   // text editor (TextEditorViewController.swift)

    @State private var swiping = false   // true while a row's swipe actions are being dragged / are open
    @State private var selecting = false
    @State private var selection: Set<URL> = []
    @State private var confirmDelete = false
    @State private var moveItems: [URL] = []   // non-empty = move picker is showing
    @State private var copyItems: [URL] = []   // non-empty = copy picker is showing
    @State private var infoTarget: LibraryEntry?

    @State private var showCloud = false
    @State private var showStorage = false
    @State private var showTrash = false
    @State private var hits: [LibrarySearchHit] = []
    @State private var searching = false
    @State private var undoItems: [LibraryTrashItem] = []
    @State private var undoToken = 0
    @State private var footprint: Int64 = 0          // recursive size of the current folder
    @State private var childCounts: [URL: Int] = [:]
    @State private var freeBytes: Int64 = 0

    // Device <-> Cloud (Google Drive) source switching, root only
    @State private var source: LibrarySource = .device          // drives gauge / header / toolbar immediately
    @State private var contentSource: LibrarySource = .device   // drives the rows; flips after the exit animation
    @State private var rowsOut = false
    @State private var outDX: CGFloat = 0
    @State private var entranceOn = false
    @State private var entranceX: CGFloat = 0
    @State private var switchTask: Task<Void, Never>?
    @StateObject private var driveUI = DriveUI(folderID: "root")
    @ObservedObject private var drive = DriveStore.shared
    @ObservedObject private var driveRoot = DriveStore.shared.model(for: "root")
    @ObservedObject private var driveAuth = GoogleAuth.shared

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: LibraryEntry?
    @State private var renameText = ""
    @State private var errorText: String?
    @State private var busyText: String?

    // MARK: View / sort preferences (global default or per-folder override)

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
        if !query.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(query) } }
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
        // reverse inside each group; folders stay on top
        return Array(ordered.filter(\.isDirectory).reversed()) + Array(ordered.filter { !$0.isDirectory }.reversed())
    }

    private var cloudMode: Bool { isRoot && source == .cloud }
    private var showsCloudRows: Bool { isRoot && contentSource == .cloud }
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

    /// Names in every subfolder + text inside text/code files. Debounced, cancellable.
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
        let e = entry(for: h)
        if e.isDirectory { pushChain(to: e.url) }
        else { open(e, query: h.snippet != nil ? trimmedQuery : nil) }   // content hit: editor jumps to the match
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
            .buttonStyle(.plain)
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
            ProgressView()
            Text("Searching names and text…").font(.subheadline).foregroundColor(LibraryTheme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    // MARK: Body

    var body: some View {
        Group {
            if mode == .grid { gridView } else { listView }
        }
        .libraryScreenBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !undoItems.isEmpty { undoToast }
                if selecting { selectionBar }
                Color.clear.frame(height: bottomInset)
            }
            .animation(.snappy, value: undoItems.isEmpty)
        }
        .overlay {
            if !showsCloudRows && (isSearching ? (!searching && shownHits.isEmpty) : shown.isEmpty) { emptyState }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(selecting)
        .toolbar { toolbarContent }
        .onAppear {
            folderPref = LibraryFolderPrefs.load(url)
            reload()
            if cloudMode && isSearching { Task { await drive.runSearch(trimmedQuery) } }   // coming back from a Drive folder
        }
        .libraryLiveUpdates(url: url, reload: reload)
        .task(id: "\(query)|\(cloudMode)") { await runSearch() }
        .task(id: "\(isRoot)|\(cloudMode)|\(driveAuth.isSignedIn)") { await syncCloud() }
        .refreshable {
            reload()
            if cloudMode {
                await driveRoot.load(force: true)
                await drive.refreshQuota()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FileDownloaded"))) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .blobStoreDidAddFile)) { _ in
            reload()   // browser / download-manager file finished (Documents/Downloads)
        }
        .quickLookPreview($previewURL)
        .modifier(LibraryTextEditorCover(target: $editorTarget, onDismiss: reload))
        .libraryActions(directory: url,
                        bottomInset: bottomInset,
                        hidden: selecting || swiping || !undoItems.isEmpty || cloudMode,
                        onNewFolder: { newFolderName = ""; showNewFolder = true },
                        onTerminal: { showTerminal = true },
                        reload: reload)
        .driveLayer(ui: driveUI, model: driveRoot, active: cloudMode, bottomInset: bottomInset)
        .overlay {
            if let busyText {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(busyText).font(.subheadline).foregroundColor(.white)
                }
                .padding(24)
                .libraryCard()
            }
        }
        .allowsHitTesting(busyText == nil)
        .sheet(isPresented: $showTerminal, onDismiss: reload) {
            LibraryTerminalSheet(directory: url) { showTerminal = false }
                .ignoresSafeArea()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: Binding(get: { !moveItems.isEmpty },
                                    set: { if !$0 { moveItems = [] } })) {
            LibraryMovePicker(items: moveItems, startAt: url) { items, dest in
                move(items, to: dest)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: Binding(get: { !copyItems.isEmpty },
                                    set: { if !$0 { copyItems = [] } })) {
            LibraryMovePicker(items: copyItems, startAt: url, mode: .copy) { items, dest in
                copy(items, to: dest)
            }
            .presentationDetents([.large])
        }
        .sheet(item: $infoTarget) { e in
            LibraryInfoView(entry: e)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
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
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == shown.count ? "None" : "All") {
                    selection = selection.count == shown.count ? [] : Set(shown.map(\.url))
                }
                .foregroundColor(LibraryTheme.accent)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { exitSelection() }.fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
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
                    Button { selecting = true } label: { Label("Select", systemImage: "checkmark.circle") }
                    Button { showTrash = true } label: { Label("Trash", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(LibraryTheme.bar))
                }
            }
        }
    }

    // MARK: Header (title + search + stats + filters)

    private var titleText: String {
        if selecting { return selection.isEmpty ? "Select" : "\(selection.count) Selected" }
        if cloudMode { return "Google Drive" }
        return isRoot ? "Library" : url.lastPathComponent
    }

    private var eyebrowText: String {
        isRoot ? "Files · Documents" : "Library · \(url.deletingLastPathComponent().lastPathComponent == "Documents" ? "Folder" : url.deletingLastPathComponent().lastPathComponent)"
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
    }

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

    private var pathText: String {
        let base = LibraryStore.documents.path
        let rel = url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : "/" + url.lastPathComponent
        return "~/Documents" + rel
    }

    private var pathComponents: [String] {
        let base = LibraryStore.documents.path
        guard url.path.hasPrefix(base) else { return [url.lastPathComponent] }
        return url.path.dropFirst(base.count).split(separator: "/").map(String.init)
    }

    private var breadcrumb: some View {
        HStack(spacing: 8) {
            Circle().fill(LibraryTheme.accent).frame(width: 8, height: 8)
                .shadow(color: LibraryTheme.accent, radius: 5)
                .padding(.leading, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Text("~/").font(.system(size: 13, design: .monospaced)).foregroundColor(LibraryTheme.secondary)
                        crumb("Documents", depth: 0)
                        ForEach(Array(pathComponents.enumerated()), id: \.offset) { i, name in
                            Text("/").font(.system(size: 13, design: .monospaced)).foregroundColor(LibraryTheme.secondary)
                            crumb(name, depth: i + 1)
                        }
                        Color.clear.frame(width: 1, height: 1).id("end")
                    }
                }
                .onAppear { proxy.scrollTo("end", anchor: .trailing) }
            }
            if folderPref != nil {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .accessibilityLabel("This folder has its own view and sort settings")
            }
            Text("\(isSearching ? shownHits.count : shown.count) item\(!isSearching && shown.count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(LibraryTheme.secondary)
                .fixedSize()
                .padding(.trailing, 4)
        }
        .frame(height: 38)
    }

    private func crumb(_ name: String, depth: Int) -> some View {
        let current = depth == pathComponents.count
        return Button { onPop?(pathComponents.count - depth) } label: {
            Text(name)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(current ? LibraryTheme.accentSoft : LibraryTheme.secondary)
                .padding(.horizontal, 6).frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current || onPop == nil)
        .accessibilityLabel(current ? "Current folder \(name)" : "Go to \(name)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                if isRoot && !selecting {
                    Text(cloudMode ? (driveAuth.email ?? "Cloud storage") : greeting)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .foregroundColor(LibraryTheme.secondary)
                }
                Text(titleText)
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .id(titleText)
                    .transition(.blurReplace)
                Text(summaryText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(LibraryTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.smooth(duration: 0.45), value: titleText)

            if isRoot && !selecting && !isSearching {
                LibraryInfinityGauge(
                    source: source,
                    usedFraction: Double(footprint) / Double(max(footprint + freeBytes, 1)),
                    usedText: ByteCountFormatter.string(fromByteCount: footprint, countStyle: .file),
                    freeText: ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file),
                    cloudFraction: driveAuth.isSignedIn ? drive.quotaFraction : nil,
                    cloudDetail: drive.quotaDetail,
                    onSelect: switchSource)
            }

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundColor(LibraryTheme.secondary)
                TextField("", text: $query, prompt: Text(cloudMode ? "Search Google Drive" : "Search names and file contents").foregroundColor(LibraryTheme.secondary))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(LibraryTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .libraryCard(corner: 26)

            if cloudMode {
                DriveBreadcrumb(trail: [],
                                count: drive.visibleCount(model: driveRoot, query: trimmedQuery, filter: filter),
                                onPop: nil)
            } else {
                breadcrumb
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryFilter.allCases) { f in
                        let on = filter == f
                        Button { withAnimation(.easeOut(duration: 0.15)) { filter = f } } label: {
                            Label(f.title, systemImage: f.icon)
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .foregroundColor(on ? LibraryTheme.accentSoft : LibraryTheme.secondary)
                                .background(Capsule().fill(on ? LibraryTheme.tile : LibraryTheme.card))
                                .overlay(Capsule().stroke(on ? LibraryTheme.accent.opacity(0.6) : LibraryTheme.stroke, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            LibraryIconTile(symbol: (entries.isEmpty && !isSearching) ? "folder" : "magnifyingglass", side: 56)
            Text((entries.isEmpty && !isSearching) ? "Empty folder" : "No matches")
                .font(.headline).foregroundColor(.white)
            if isSearching {
                Text("Searched names and text inside files").font(.subheadline).foregroundColor(LibraryTheme.secondary)
            } else if entries.isEmpty {
                Text("Tap + to add files").font(.subheadline).foregroundColor(LibraryTheme.secondary)
            }
        }
        .padding(.top, 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }

    // MARK: List mode

    private var listView: some View {
        List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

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
                        .listRowBackground(LibraryRowBackground())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
            } else {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, entry in
                cell(entry, chevron: false) { listLabel(entry) }
                    .libraryRowFX(rowFX, index: i)
                    .listRowBackground(LibraryRowBackground().libraryRowFX(rowFX, index: i))
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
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
                            Button { unzip(entry) } label: { Label("Unzip", systemImage: "arrow.up.bin") }
                                .tint(LibraryTheme.accent)
                        } else {
                            Button { zip(entry) } label: { Label("Zip", systemImage: "doc.zipper") }
                                .tint(LibraryTheme.tile)
                        }
                    }
                    .contextMenu { menu(entry) }
            }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollIndicators(.hidden)
        // Hide the floating "+" while a row is being swiped (its swipe actions
        // would sit underneath it). It returns on any tap (which also closes
        // the row) or when the user scrolls vertically.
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

    private func listLabel(_ e: LibraryEntry) -> some View {
        HStack(spacing: 14) {
            if selecting { checkmark(e) }
            LibraryTile(entry: e, side: 46, iconSize: 19, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name).font(.system(size: 16, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Text(subtitle(e)).font(.system(size: 13)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if e.isDirectory && !selecting {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(LibraryTheme.chevron)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: Grid mode

    private var gridView: some View {
        ScrollView(showsIndicators: false) {
            header.padding(.horizontal, 20).padding(.top, 4)
            if showsCloudRows {
                LibraryDriveGrid(model: driveRoot, ui: driveUI, query: trimmedQuery, filter: filter,
                                 sort: sort, reversed: reversed, fx: driveFX, onOpen: openDrive)
                    .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16)
            } else if isSearching {
                LazyVStack(spacing: 10) {
                    if searching && shownHits.isEmpty { searchingRow }
                    ForEach(shownHits) { h in
                        searchRow(h)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .libraryCard(corner: 18)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 18) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, entry in
                        cell(entry, chevron: true) { gridLabel(entry) }
                            .buttonStyle(.plain)
                            .contextMenu { menu(entry) }
                            .libraryRowFX(rowFX, index: i)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16)
            }
        }
    }

    private func gridLabel(_ e: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if e.kind == .image || e.kind == .video {
                LibraryTile(entry: e, iconSize: 34, corner: 14)
                    .padding(.bottom, 10)
            } else {
                LibraryTile(entry: e, side: 40, iconSize: 18, corner: 12)
                Spacer(minLength: 16)
            }
            Text(e.name)
                .font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                .lineLimit(2)
            Text(subtitle(e))
                .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                .lineLimit(1).padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .libraryCard()
        .background(alignment: .topLeading) {
            if e.isDirectory {
                // little folder tab peeking out above the card
                UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                    .fill(e.tint.opacity(0.28))
                    .frame(width: 56, height: 10)
                    .padding(.leading, 16)
                    .offset(y: -7)
            }
        }
        .overlay(alignment: .topTrailing) {
            if selecting { checkmark(e).padding(10) }
        }
        .contentShape(Rectangle())
    }

    // MARK: Shared cell / helpers

    @ViewBuilder
    private func cell<Content: View>(_ e: LibraryEntry, chevron: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        if selecting {
            Button { toggle(e) } label: { content() }.buttonStyle(.plain)
        } else if e.isDirectory, let onOpen {
            Button { onOpen(e.url) } label: { content() }.buttonStyle(.plain)
        } else if e.isDirectory {
            if chevron {
                NavigationLink(value: e.url) { content() }.buttonStyle(.plain)
            } else {
                // hides the system disclosure chevron; list row draws its own
                ZStack {
                    content()
                    NavigationLink(value: e.url) { EmptyView() }.opacity(0)
                }
            }
        } else {
            Button { open(e) } label: { content() }.buttonStyle(.plain)
        }
    }

    /// Audio plays in the Music tab; text-like files open in the editor; everything else in Quick Look.
    private func open(_ e: LibraryEntry, query: String? = nil) {
        if e.kind == .audio { playInMusicTab(e); return }
        if e.isEditableText { openEditor(e, query: query) } else { previewURL = e.url }
    }

    private func playInMusicTab(_ e: LibraryEntry) {
        var queue = shown.filter { $0.kind == .audio }.map(\.url)
        if !queue.contains(e.url) { queue = [e.url] }   // e.g. opened from a deep-search hit
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        NotificationCenter.default.post(name: .playInMusicTab, object: nil,
                                        userInfo: ["url": e.url, "queue": queue])
    }

    private func openEditor(_ e: LibraryEntry, query: String? = nil) {
        guard e.size <= LibraryEntry.maxEditableSize else {
            errorText = "\"\(e.name)\" is too large to edit (limit \(ByteCountFormatter.string(fromByteCount: LibraryEntry.maxEditableSize, countStyle: .file)))."
            return
        }
        editorTarget = LibraryEditorTarget(url: e.url, query: query)
    }

    private func checkmark(_ e: LibraryEntry) -> some View {
        let on = selection.contains(e.url)
        return Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(on ? Color.white : LibraryTheme.secondary, on ? LibraryTheme.accent : Color.clear)
            .background(Circle().fill(Color.black.opacity(0.35)).padding(2))
    }

    private func subtitle(_ e: LibraryEntry) -> String {
        var parts: [String] = []
        if e.isDirectory, let n = childCounts[e.url] { parts.append("\(n) item\(n == 1 ? "" : "s")") }
        if !e.isDirectory { parts.append(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) }
        if let m = e.modified { parts.append(m.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? "Folder" : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func menu(_ entry: LibraryEntry) -> some View {
        if !entry.isDirectory {
            if entry.isEditableText {
                Button { previewURL = entry.url } label: { Label("Quick Look", systemImage: "eye") }
            } else {
                Button { openEditor(entry) } label: { Label("Open in Editor", systemImage: "square.and.pencil") }
            }
        }
        ShareLink(item: entry.url)
        if driveAuth.isSignedIn {
            Button { driveUI.upload([entry.url], scoped: false, parent: "root") } label: {
                Label("Upload to Drive", systemImage: "icloud.and.arrow.up")
            }
        }
        Button { selecting = true; selection = [entry.url] } label: {
            Label("Select", systemImage: "checkmark.circle")
        }
        Button { zip(entry) } label: { Label("Zip", systemImage: "doc.zipper") }
        if isZip(entry) {
            Button { unzip(entry) } label: { Label("Unzip", systemImage: "arrow.up.bin") }
        }
        Button { duplicate(entry) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { beginRename(entry) } label: { Label("Rename", systemImage: "pencil") }
        Button { moveItems = [entry.url] } label: { Label("Move…", systemImage: "folder") }
        Button { copyItems = [entry.url] } label: { Label("Copy to…", systemImage: "doc.on.doc") }
        Button { infoTarget = entry } label: { Label("Info", systemImage: "info.circle") }
        Button(role: .destructive) { delete(entry) } label: { Label("Move to Trash", systemImage: "trash") }
    }

    // MARK: Selection

    private var selectionBar: some View {
        HStack(spacing: 10) {
            ShareLink(items: Array(selection)) { dockIcon("square.and.arrow.up", .white) }
                .accessibilityLabel("Share")
            Button { moveItems = Array(selection) } label: { dockIcon("folder", .white) }
                .accessibilityLabel("Move")
            Button { copyItems = Array(selection) } label: { dockIcon("doc.on.doc", .white) }
                .accessibilityLabel("Copy")
            Button { zipSelected() } label: { dockIcon("doc.zipper", .white) }
                .accessibilityLabel("Zip")
            Button(role: .destructive) { confirmDelete = true } label: { dockIcon("trash", LibraryTheme.danger) }
                .accessibilityLabel("Delete")
        }
        .padding(8)
        .background(Capsule().fill(LibraryTheme.bar))
        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
        .opacity(selection.isEmpty ? 0.5 : 1)
        .disabled(selection.isEmpty)
        .padding(.bottom, 8)
    }

    private func dockIcon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 19, weight: .medium))
            .foregroundColor(color)
            .frame(width: 52, height: 48)
            .background(Capsule().fill(Color.white.opacity(0.07)))
    }

    private func toggle(_ e: LibraryEntry) {
        if selection.contains(e.url) { selection.remove(e.url) } else { selection.insert(e.url) }
    }

    private func exitSelection() { selecting = false; selection = [] }

    private func zipSelected() {
        let items = Array(selection)
        guard !items.isEmpty else { return }
        let name = items.count == 1 ? items[0].deletingPathExtension().lastPathComponent : "Archive"
        let dest = LibraryStore.uniqueURL(url.appendingPathComponent(name + ".zip"))
        exitSelection()
        runBusy("Zipping…") { try LibraryZip.zip(items: items, to: dest) }
    }

    private func deleteSelected() {
        let urls = Array(selection)
        exitSelection()
        moveToTrash(urls)
    }

    // MARK: Actions

    private func reload() {
        entries = LibraryStore.entries(in: url)
        let dir = url
        let dirs = entries.filter(\.isDirectory).map(\.url)
        Task {
            let size = await Task.detached(priority: .utility) { LibraryStore.footprint(of: dir) }.value
            let counts = await Task.detached(priority: .utility) { LibraryStore.childCounts(dirs) }.value
            footprint = size
            childCounts = counts
        }
        if isRoot {
            Task.detached(priority: .background) { LibraryTrash.purgeExpired() }
            LibraryFolderPrefs.prune()
            Task { freeBytes = await Task.detached(priority: .utility) { LibraryStore.freeSpace() }.value }
        }
        selection = selection.filter { s in entries.contains { $0.url == s } }
    }

    // MARK: Device <-> Cloud

    /// Gauge tap. Gauge/header react at once; the rows slide out, swap, and stagger back in.
    private func switchSource(_ new: LibrarySource) {
        guard !selecting else { return }
        if new == source {
            if new == .device { showStorage = true }      // tapping the active Device side opens Storage, as before
            return
        }
        outDX = new == .cloud ? -44 : 44
        withAnimation(.smooth(duration: 0.45)) { source = new }
        withAnimation(.easeIn(duration: 0.18)) { rowsOut = true }
        switchTask?.cancel()
        switchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled else { return }        // a newer tap finishes the swap
            entranceX = -outDX                             // new rows arrive from the opposite side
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

    private func beginRename(_ e: LibraryEntry) { renameTarget = e; renameText = e.name }

    // MARK: Zip / Unzip

    private func isZip(_ e: LibraryEntry) -> Bool {
        !e.isDirectory && e.url.pathExtension.lowercased() == "zip"
    }

    private func zip(_ e: LibraryEntry) {
        let base = e.isDirectory ? e.name : e.url.deletingPathExtension().lastPathComponent
        let dest = LibraryStore.uniqueURL(url.appendingPathComponent(base + ".zip"))
        let source = e.url
        runBusy("Zipping…") { try LibraryZip.zip(items: [source], to: dest) }
    }

    private func unzip(_ e: LibraryEntry) {
        let base = e.url.deletingPathExtension().lastPathComponent
        let dest = LibraryStore.uniqueURL(url.appendingPathComponent(base, isDirectory: true))
        let source = e.url
        runBusy("Unzipping…") { try LibraryZip.unzip(source, to: dest) }
    }

    private func runBusy(_ text: String, _ work: @escaping @Sendable () throws -> Void) {
        busyText = text
        Task.detached {
            do {
                try work()
                await MainActor.run { busyText = nil; reload() }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { busyText = nil; errorText = message; reload() }
            }
        }
    }

    private func duplicate(_ e: LibraryEntry) {
        let dest = LibraryStore.uniqueURL(e.url.deletingLastPathComponent()
            .appendingPathComponent(e.name, isDirectory: e.isDirectory))
        let source = e.url
        runBusy("Duplicating…") { try FileManager.default.copyItem(at: source, to: dest) }
    }

    /// Moves `items` into `destDir`. Name clashes get "name 2" style suffixes
    /// (same as Duplicate) instead of failing or overwriting.
    private func move(_ items: [URL], to destDir: URL) {
        let destPath = destDir.resolvingSymlinksInPath().path
        let pairs: [(URL, URL)] = items.compactMap { src in
            // Already there -> nothing to do.
            guard src.deletingLastPathComponent().resolvingSymlinksInPath().path != destPath else { return nil }
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let dst = LibraryStore.uniqueURL(
                destDir.appendingPathComponent(src.lastPathComponent, isDirectory: isDir))
            return (src, dst)
        }
        if selecting { exitSelection() }
        guard !pairs.isEmpty else { return }
        runBusy("Moving…") {
            for (src, dst) in pairs { try FileManager.default.moveItem(at: src, to: dst) }
        }
    }

    /// Copies `items` into `destDir`. Name clashes get "name 2" style suffixes, so nothing is overwritten.
    private func copy(_ items: [URL], to destDir: URL) {
        let pairs: [(URL, URL)] = items.map { src in
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let dst = LibraryStore.uniqueURL(destDir.appendingPathComponent(src.lastPathComponent, isDirectory: isDir))
            return (src, dst)
        }
        if selecting { exitSelection() }
        guard !pairs.isEmpty else { return }
        runBusy(pairs.count == 1 ? "Copying…" : "Copying \(pairs.count) items…") {
            for (src, dst) in pairs { try FileManager.default.copyItem(at: src, to: dst) }
        }
    }

    private func delete(_ e: LibraryEntry) { moveToTrash([e.url]) }

    /// Soft delete: items go to Documents/.Trash and can be undone for a few seconds (or restored from Trash).
    private func moveToTrash(_ urls: [URL]) {
        var done: [LibraryTrashItem] = []
        for u in urls {
            do { done.append(try LibraryTrash.trash(u)) }
            catch { errorText = error.localizedDescription }
        }
        hits.removeAll { h in urls.contains(h.url) }
        reload()
        guard !done.isEmpty else { return }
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
        HStack(spacing: 14) {
            Text(undoItems.count == 1 ? "Moved \(undoItems[0].name) to Trash" : "Moved \(undoItems.count) items to Trash")
                .font(.system(size: 14, weight: .medium)).foregroundColor(.white).lineLimit(1)
            Spacer(minLength: 4)
            Button("Undo") { undoTrash() }
                .font(.system(size: 14, weight: .bold)).foregroundColor(LibraryTheme.accentSoft)
        }
        .padding(.horizontal, 18).frame(height: 52)
        .background(Capsule().fill(LibraryTheme.bar))
        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
        .padding(.horizontal, 20).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        do {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(name),
                                                    withIntermediateDirectories: false)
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

// MARK: - Move picker

/// Sheet for choosing a destination folder. Browses folders only; the items
/// being moved (and therefore their descendants) are hidden so a folder can't
/// be moved into itself.
struct LibraryMovePicker: View {
    enum Mode { case move, copy }

    let items: [URL]
    let mode: Mode
    let onMove: ([URL], URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var current: URL
    @State private var folders: [LibraryEntry] = []
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var errorText: String?

    init(items: [URL], startAt: URL, mode: Mode = .move, onMove: @escaping ([URL], URL) -> Void) {
        self.items = items
        self.mode = mode
        self.onMove = onMove
        _current = State(initialValue: startAt)
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    private var atRoot: Bool { Self.same(current, LibraryStore.documents) }

    private var title: String { atRoot ? "Library" : current.lastPathComponent }

    /// Disabled when every item already lives in the folder being viewed.
    private var canMoveHere: Bool {
        mode == .copy || items.contains { !Self.same($0.deletingLastPathComponent(), current) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !atRoot {
                    Button { current = current.deletingLastPathComponent() } label: {
                        row(icon: "arrow.turn.left.up", name: "Up one level", chevron: false)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
                ForEach(folders) { f in
                    Button { current = f.url } label: {
                        row(icon: "folder.fill", name: f.name, chevron: true)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
                if folders.isEmpty {
                    Text("No subfolders")
                        .font(.subheadline)
                        .foregroundColor(LibraryTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryScreenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { newFolderName = ""; showNewFolder = true } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .foregroundColor(LibraryTheme.accent)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    onMove(items, current)
                    dismiss()
                } label: {
                    Text("\(mode == .copy ? "Copy" : "Move") \(items.count == 1 ? "Item" : "\(items.count) Items") Here")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Capsule().fill(canMoveHere ? LibraryTheme.accent : LibraryTheme.bar))
                }
                .disabled(!canMoveHere)
                .opacity(canMoveHere ? 1 : 0.5)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .alert("New Folder", isPresented: $showNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") { createFolder() }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Error", isPresented: Binding(get: { errorText != nil },
                                                 set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .onAppear(perform: loadFolders)
        .onChange(of: current) { _, _ in loadFolders() }
    }

    private func row(icon: String, name: String, chevron: Bool) -> some View {
        HStack(spacing: 14) {
            LibraryIconTile(symbol: icon, side: 40)
            Text(name)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(LibraryTheme.chevron)
            }
        }
        .contentShape(Rectangle())
    }

    private func loadFolders() {
        folders = LibraryStore.entries(in: current).filter { e in
            e.isDirectory && !items.contains { Self.same($0, e.url) }
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        do {
            try FileManager.default.createDirectory(at: current.appendingPathComponent(name),
                                                    withIntermediateDirectories: false)
            loadFolders()
        } catch { errorText = error.localizedDescription }
    }
}

// MARK: - Terminal bridge

struct LibraryTerminalSheet: UIViewControllerRepresentable {
    let directory: URL
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> RSMiniTerminalViewController {
        let vc = RSMiniTerminalViewController(startDirectory: directory)
        vc.onClose = onClose
        return vc
    }

    func updateUIViewController(_ vc: RSMiniTerminalViewController, context: Context) {}
}

// MARK: - GitHub clone bridge

/// Glue between RSGitHub's "Clone Repository" card and the Library tab.
/// Clones land in  Documents/GitHub Clones/<owner>/<repo>  — i.e. in the
/// Library root — so they show up in the file browser immediately.
enum GitHubCloneBridge {
    static let rootFolderName = "GitHub Clones"

    /// Destination folder for a repo: Documents/GitHub Clones/<owner>/<repo>.
    static func folder(owner: String, repo: String) -> URL {
        LibraryStore.documents
            .appendingPathComponent(rootFolderName, isDirectory: true)
            .appendingPathComponent(sanitize(owner), isDirectory: true)
            .appendingPathComponent(sanitize(repo), isDirectory: true)
    }

    /// Extracts a GitHub zipball and installs it at `destination`, replacing
    /// any previous copy. GitHub wraps the archive in a single top-level
    /// "<owner>-<repo>-<sha>/" folder; that wrapper is stripped so the repo's
    /// files sit directly inside `destination`. Blocking — call off the main
    /// thread (RSGitHub runs it in a detached task).
    static func installZipball(at zipURL: URL, into destination: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("GitHubClone-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try LibraryZip.unzip(zipURL, to: extracted)

        let items = (try? fm.contentsOfDirectory(
            at: extracted, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        let visible = items.filter { $0.lastPathComponent != "__MACOSX" }
        let root: URL
        if visible.count == 1,
           (try? visible[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            root = visible[0]
        } else {
            root = extracted
        }

        try fm.createDirectory(at: destination.deletingLastPathComponent(),
                               withIntermediateDirectories: true)

        // Swap in the new copy; keep the old one until the move succeeds.
        var backup: URL?
        if fm.fileExists(atPath: destination.path) {
            let b = staging.appendingPathComponent("previous", isDirectory: true)
            try fm.moveItem(at: destination, to: b)
            backup = b
        }
        do {
            try fm.moveItem(at: root, to: destination)
        } catch {
            if let backup { try? fm.moveItem(at: backup, to: destination) }
            throw error
        }
    }

    /// Tells the Library tab (and anything else listening) to refresh.
    static func postDownloaded() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
        }
    }

    private static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:")
        let cleaned = s.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "repo" : cleaned
    }
}
