//
//  LibraryStorageView.swift
//  Storage breakdown by kind + largest files (opened from the Device loop of the ∞ gauge).
//

import SwiftUI

nonisolated struct LibraryFileStat: Sendable {
    let url: URL
    let size: Int64
    let modified: Date?
}

nonisolated enum LibraryStorageScan {
    static func run() -> (files: [LibraryFileStat], trash: Int64, artwork: Int64, free: Int64) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        var files: [LibraryFileStat] = []
        if let walker = fm.enumerator(at: docs, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            for case let u as URL in walker {
                let v = try? u.resourceValues(forKeys: Set(keys))
                if v?.isRegularFile == true {
                    files.append(LibraryFileStat(url: u, size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate))
                }
            }
        }
        return (files, LibraryStore.footprint(of: LibraryTrash.root), ArtworkDisk.size(), LibraryStore.freeSpace())
    }
}

extension LibraryKind {
    var title: String {
        switch self {
        case .folder:   return "Folders"
        case .video:    return "Video"
        case .audio:    return "Audio"
        case .subtitle: return "Subtitles"
        case .image:    return "Images"
        case .text:     return "Text and code"
        case .model:    return "Models"
        case .archive:  return "Archives"
        case .other:    return "Other"
        }
    }
}

struct LibraryStorageView: View {
    var onChange: () -> Void

    private struct KindRow: Identifiable {
        let kind: LibraryKind
        let bytes: Int64
        let count: Int
        var id: Int { kind.rank }
    }

    private struct Summary {
        var used: Int64
        var free: Int64
        var trash: Int64
        var artwork: Int64
        var kinds: [KindRow]
        var largest: [LibraryEntry]
    }

    @Environment(\.dismiss) private var dismiss
    @State private var data: Summary?
    @State private var confirmEmpty = false
    @State private var confirmClearArtwork = false

    var body: some View {
        NavigationStack {
            Group {
                if let data { content(data) }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .libraryBackground()
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
            .confirmationDialog("Permanently delete everything in Trash?",
                                isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("Empty Trash", role: .destructive) {
                    LibraryTrash.emptyAll(); onChange(); Task { await load() }
                }
            } message: { Text("This can't be undone.") }
            .confirmationDialog("Clear the artwork cache?",
                                isPresented: $confirmClearArtwork, titleVisibility: .visible) {
                Button("Clear Artwork Cache", role: .destructive) {
                    Task {
                        await MusicArtworkStore.shared.clearDiskCache()
                        await load()
                    }
                }
            } message: { Text("Covers are re-created automatically the next time they're needed.") }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .task { await load() }
    }

    // MARK: Content
    //
    // One ForEach over ONE list of rows with stable ids. The old layout mixed conditional rows
    // (`if d.trash > 0 { … }`) with several ForEach blocks; when a trashed file made the Trash
    // row appear and a new file enter the "Largest" top 20 in the same update, SwiftUI's row
    // count and UIKit's disagreed and the app crashed (NSInternalInconsistencyException).

    private enum Row: Identifiable {
        case summary
        case kind(KindRow)
        case trash
        case artwork
        case largestHeader
        case largest(LibraryEntry)

        var id: String {
            switch self {
            case .summary:        return "summary"
            case .kind(let k):    return "kind-\(k.id)"
            case .trash:          return "trash"
            case .artwork:        return "artwork"
            case .largestHeader:  return "largest-header"
            case .largest(let e): return "file-\(e.url.path)"
            }
        }
    }

    private func rows(for d: Summary) -> [Row] {
        var out: [Row] = [.summary]
        out += d.kinds.map { Row.kind($0) }
        if d.trash > 0   { out.append(.trash) }
        if d.artwork > 0 { out.append(.artwork) }
        if !d.largest.isEmpty {
            out.append(.largestHeader)
            out += d.largest.map { Row.largest($0) }
        }
        return out
    }

    private func content(_ d: Summary) -> some View {
        List {
            ForEach(rows(for: d)) { row in
                rowView(row, d)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
    }

    @ViewBuilder
    private func rowView(_ row: Row, _ d: Summary) -> some View {
        switch row {
        case .summary:        summaryRow(d)
        case .kind(let k):    kindRow(k)
        case .trash:          trashRow(d)
        case .artwork:        artworkRow(d)
        case .largestHeader:
            LibrarySectionLabel("Largest files")
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 4, trailing: 20))
        case .largest(let e): largeRow(e)
        }
    }

    private func summaryRow(_ d: Summary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteCountFormatter.string(fromByteCount: d.used, countStyle: .file))
                    .font(.system(size: 34, weight: .heavy, design: .rounded)).foregroundColor(.white)
                Text("in Library, \(ByteCountFormatter.string(fromByteCount: d.free, countStyle: .file)) free on this device")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(LibraryTheme.secondary)
            }
            bar(d)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
    }

    private func kindRow(_ k: KindRow) -> some View {
        HStack(spacing: 14) {
            Circle().fill(k.kind.tint).frame(width: 10, height: 10)
            Text(k.kind.title).font(.system(size: 16, weight: .medium)).foregroundColor(.white)
            Text("\(k.count)").font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
            Spacer(minLength: 0)
            Text(ByteCountFormatter.string(fromByteCount: k.bytes, countStyle: .file))
                .font(.system(size: 14, weight: .semibold)).foregroundColor(LibraryTheme.secondary)
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 14, leading: 30, bottom: 14, trailing: 30))
    }

    private func trashRow(_ d: Summary) -> some View {
        HStack(spacing: 14) {
            LibraryIconTile(symbol: "trash", side: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text("Trash").font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                Text(ByteCountFormatter.string(fromByteCount: d.trash, countStyle: .file))
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 0)
            Button("Empty") { confirmEmpty = true }
                .font(.system(size: 14, weight: .semibold)).foregroundColor(LibraryTheme.danger)
                .buttonStyle(.plain)
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
    }

    private func artworkRow(_ d: Summary) -> some View {
        HStack(spacing: 14) {
            LibraryIconTile(symbol: "photo.stack", side: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text("Artwork cache").font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                Text("\(ByteCountFormatter.string(fromByteCount: d.artwork, countStyle: .file)) · not counted in Library")
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 0)
            Button("Clear") { confirmClearArtwork = true }
                .font(.system(size: 14, weight: .semibold)).foregroundColor(LibraryTheme.danger)
                .buttonStyle(.plain)
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
    }

    private func bar(_ d: Summary) -> some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(d.kinds) { k in
                    Rectangle().fill(k.kind.tint)
                        .frame(width: max(4, g.size.width * CGFloat(k.bytes) / CGFloat(max(d.used, 1))))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(LibraryTheme.bar)
        .clipShape(Capsule())
    }

    private func largeRow(_ e: LibraryEntry) -> some View {
        HStack(spacing: 14) {
            LibraryTile(entry: e, side: 44, iconSize: 18, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name).font(.system(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Text(Self.folder(of: e.url))
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                .font(.system(size: 14, weight: .semibold)).foregroundColor(LibraryTheme.secondary)
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
        .swipeActions(edge: .trailing) {
            Button { moveToTrash(e) } label: {
                Label("Trash", systemImage: "trash")
            }.tint(LibraryTheme.danger)
        }
        .contextMenu {
            Button(role: .destructive) { moveToTrash(e) } label: {
                Label("Move to Trash", systemImage: "trash")
            }
        }
    }

    // MARK: Data

    /// Soft-delete: the file goes to Documents/.Trash (restorable for 30 days) instead of being erased.
    /// The list is updated ONCE, by `load()`, after the move has finished.
    private func moveToTrash(_ e: LibraryEntry) {
        let url = e.url
        Task {
            _ = await Task.detached(priority: .userInitiated) { try? LibraryTrash.trash(url) }.value
            onChange()
            await load()
        }
    }

    private func load() async {
        let scan = await Task.detached(priority: .userInitiated) { LibraryStorageScan.run() }.value

        var buckets: [LibraryKind: (bytes: Int64, count: Int)] = [:]
        var entries: [LibraryEntry] = []
        var used: Int64 = 0
        for f in scan.files {
            let e = LibraryEntry(url: f.url, isDirectory: false, size: f.size, modified: f.modified)
            let cur = buckets[e.kind] ?? (0, 0)
            buckets[e.kind] = (cur.bytes + f.size, cur.count + 1)
            used += f.size
            entries.append(e)
        }
        let kinds = buckets.map { KindRow(kind: $0.key, bytes: $0.value.bytes, count: $0.value.count) }
            .filter { $0.bytes > 0 }
            .sorted { $0.bytes > $1.bytes }
        let largest = Array(entries.filter { $0.size > 0 }.sorted { $0.size > $1.size }.prefix(20))
        data = Summary(used: used, free: scan.free, trash: scan.trash, artwork: scan.artwork,
                       kinds: kinds, largest: largest)
    }

    private static func folder(of url: URL) -> String {
        let base = LibraryStore.documents.resolvingSymlinksInPath().path
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let rel = parent.hasPrefix(base) ? String(parent.dropFirst(base.count)) : ""
        return "Documents" + rel
    }
}
