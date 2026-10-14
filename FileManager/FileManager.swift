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

    var tint: Color { LibraryTheme.accentSoft }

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

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var title: String { self == .list ? "List" : "Grid" }
    var icon: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

enum LibrarySort: String, CaseIterable, Identifiable {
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
                LibraryTheme.tile
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                } else {
                    Image(systemName: entry.icon)
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundColor(entry.kind.tint)
                }
            }
        }
        .clipShape(shape)
        .task(id: entry.url) {
            guard entry.kind == .image else { return }
            thumb = await LibraryThumb.load(entry.url, maxPixel: 360)
        }
    }
}

// MARK: - Root (used by MainTab)

struct LibraryView: View {
    @Binding var path: NavigationPath
    var bottomInset: CGFloat = 0

    var body: some View {
        NavigationStack(path: $path) {
            LibraryFolderView(url: LibraryStore.documents, bottomInset: bottomInset, isRoot: true,
                              onOpen: { path.append($0) })
                .navigationDestination(for: URL.self) { url in
                    LibraryFolderView(url: url, bottomInset: bottomInset, isRoot: false,
                                      onOpen: { path.append($0) })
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

    @AppStorage("library.viewMode") private var mode: LibraryViewMode = .list
    @AppStorage("library.sort") private var sort: LibrarySort = .name

    @State private var entries: [LibraryEntry] = []
    @State private var query = ""
    @State private var filter: LibraryFilter = .all
    @State private var showTerminal = false
    @State private var previewURL: URL?

    @State private var swiping = false   // true while a row's swipe actions are being dragged / are open
    @State private var selecting = false
    @State private var selection: Set<URL> = []
    @State private var confirmDelete = false
    @State private var moveItems: [URL] = []   // non-empty = move picker is showing

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: LibraryEntry?
    @State private var renameText = ""
    @State private var errorText: String?
    @State private var busyText: String?

    // MARK: Derived

    private var shown: [LibraryEntry] {
        var list = entries.filter { filter.matches($0) }
        if !query.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(query) } }
        return list.sorted { a, b in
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
    }

    private var folderCount: Int { entries.filter(\.isDirectory).count }
    private var fileCount: Int { entries.count - folderCount }
    private var totalSize: Int64 { entries.reduce(0) { $0 + $1.size } }

    // MARK: Body

    var body: some View {
        Group {
            if mode == .grid { gridView } else { listView }
        }
        .libraryBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if selecting { selectionBar }
                Color.clear.frame(height: bottomInset)
            }
        }
        .overlay {
            if shown.isEmpty { emptyState }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(selecting)
        .toolbar { toolbarContent }
        .onAppear(perform: reload)
        .refreshable { reload() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FileDownloaded"))) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .blobStoreDidAddFile)) { _ in
            reload()   // browser / download-manager file finished (Documents/Downloads)
        }
        .quickLookPreview($previewURL)
        .libraryActions(directory: url,
                        bottomInset: bottomInset,
                        hidden: selecting || swiping,
                        onNewFolder: { newFolderName = ""; showNewFolder = true },
                        onTerminal: { showTerminal = true },
                        reload: reload)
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
        .confirmationDialog("Delete \(selection.count) item\(selection.count == 1 ? "" : "s")?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteSelected() }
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
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("View", selection: $mode) {
                        ForEach(LibraryViewMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    Picker("Sort By", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                    }
                    Divider()
                    Button { selecting = true } label: { Label("Select", systemImage: "checkmark.circle") }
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
        return isRoot ? "Library" : url.lastPathComponent
    }

    private var eyebrowText: String {
        isRoot ? "Files · Documents" : "Library · \(url.deletingLastPathComponent().lastPathComponent == "Documents" ? "Folder" : url.deletingLastPathComponent().lastPathComponent)"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            LibraryHeader(eyebrow: eyebrowText, title: titleText)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundColor(LibraryTheme.secondary)
                TextField("", text: $query, prompt: Text("Search").foregroundColor(LibraryTheme.secondary))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(LibraryTheme.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .libraryCard(corner: 16)

            HStack(spacing: 0) {
                stat("\(folderCount)", "Folders", "folder.fill")
                Divider().frame(height: 30).overlay(Color.white.opacity(0.08))
                stat("\(fileCount)", "Files", "doc.fill")
                Divider().frame(height: 30).overlay(Color.white.opacity(0.08))
                stat(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file), "Size", "internaldrive.fill")
            }
            .padding(.vertical, 14)
            .libraryCard()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryFilter.allCases) { f in
                        Button { withAnimation(.easeOut(duration: 0.15)) { filter = f } } label: {
                            Label(f.title, systemImage: f.icon)
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 13).padding(.vertical, 8)
                                .foregroundColor(filter == f ? .white : LibraryTheme.secondary)
                                .background(Capsule().fill(filter == f ? LibraryTheme.accent : LibraryTheme.card))
                                .overlay(Capsule().stroke(filter == f ? Color.clear : LibraryTheme.stroke, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func stat(_ value: String, _ label: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.caption).foregroundColor(LibraryTheme.accentSoft)
            Text(value).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1)
            Text(label.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1).foregroundColor(LibraryTheme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            LibraryIconTile(symbol: entries.isEmpty ? "folder" : "magnifyingglass", side: 56)
            Text(entries.isEmpty ? "Empty folder" : "No matches")
                .font(.headline).foregroundColor(.white)
            if entries.isEmpty {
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

            ForEach(shown) { entry in
                cell(entry, chevron: false) { listLabel(entry) }
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { delete(entry) } label: {
                            Label("Delete", systemImage: "trash")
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
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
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
        ScrollView {
            header.padding(.horizontal, 20).padding(.top, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 16) {
                ForEach(shown) { entry in
                    cell(entry, chevron: true) { gridLabel(entry) }
                        .buttonStyle(.plain)
                        .contextMenu { menu(entry) }
                }
            }
            .padding(16)
        }
    }

    private func gridLabel(_ e: LibraryEntry) -> some View {
        VStack(spacing: 6) {
            LibraryTile(entry: e, iconSize: 34, corner: 18)
                .overlay(alignment: .topLeading) {
                    if selecting { checkmark(e).padding(6) }
                }
            Text(e.name)
                .font(.system(size: 13, weight: .medium)).foregroundColor(.white)
                .lineLimit(2).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            if !e.isDirectory {
                Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                    .font(.caption2).foregroundColor(LibraryTheme.secondary)
            }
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
            Button { previewURL = e.url } label: { content() }.buttonStyle(.plain)
        }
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
        if !e.isDirectory { parts.append(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) }
        if let m = e.modified { parts.append(m.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? "Folder" : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func menu(_ entry: LibraryEntry) -> some View {
        ShareLink(item: entry.url)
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
        Button(role: .destructive) { delete(entry) } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: Selection

    private var selectionBar: some View {
        HStack(spacing: 32) {
            ShareLink(items: Array(selection)) {
                Label("Share", systemImage: "square.and.arrow.up").foregroundColor(.white)
            }
            Button { moveItems = Array(selection) } label: {
                Label("Move", systemImage: "folder").foregroundColor(.white)
            }
            Button { zipSelected() } label: {
                Label("Zip", systemImage: "doc.zipper").foregroundColor(.white)
            }
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("Delete", systemImage: "trash").foregroundColor(LibraryTheme.danger)
            }
        }
        .labelStyle(.iconOnly)
        .font(.system(size: 20, weight: .medium))
        .padding(.horizontal, 32).padding(.vertical, 16)
        .background(Capsule().fill(LibraryTheme.bar))
        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
        .opacity(selection.isEmpty ? 0.5 : 1)
        .disabled(selection.isEmpty)
        .padding(.bottom, 8)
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
        for u in selection {
            do { try FileManager.default.removeItem(at: u) }
            catch { errorText = error.localizedDescription }
        }
        exitSelection()
        reload()
    }

    // MARK: Actions

    private func reload() {
        entries = LibraryStore.entries(in: url)
        selection = selection.filter { s in entries.contains { $0.url == s } }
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

    private func delete(_ e: LibraryEntry) {
        do { try FileManager.default.removeItem(at: e.url); reload() }
        catch { errorText = error.localizedDescription }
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
    let items: [URL]
    let onMove: ([URL], URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var current: URL
    @State private var folders: [LibraryEntry] = []
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var errorText: String?

    init(items: [URL], startAt: URL, onMove: @escaping ([URL], URL) -> Void) {
        self.items = items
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
        items.contains { !Self.same($0.deletingLastPathComponent(), current) }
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
            .libraryBackground()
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
                    Text("Move \(items.count == 1 ? "Item" : "\(items.count) Items") Here")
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
