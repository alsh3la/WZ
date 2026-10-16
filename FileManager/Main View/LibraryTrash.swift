//
//  LibraryTrash.swift
//  Soft-delete for the Library: items move to Documents/.Trash/<uuid>/ (hidden from
//  the file list), can be restored, and are purged automatically after 30 days.
//

import SwiftUI

nonisolated struct LibraryTrashItem: Identifiable, Hashable, Sendable {
    let folder: URL            // .Trash/<uuid>
    let url: URL               // the trashed item itself
    let relativeOrigin: String // path inside Documents it came from
    let deleted: Date
    let isDirectory: Bool
    let size: Int64

    var id: URL { folder }
    var name: String { url.lastPathComponent }
    var originFolder: String {
        let parent = (relativeOrigin as NSString).deletingLastPathComponent
        return parent.isEmpty ? "Documents" : "Documents/" + parent
    }
}

nonisolated enum LibraryTrash {
    static let retentionDays = 30

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var root: URL { documents.appendingPathComponent(".Trash", isDirectory: true) }

    // MARK: Trash / restore

    @discardableResult
    static func trash(_ url: URL) throws -> LibraryTrashItem {
        let fm = FileManager.default
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(url.lastPathComponent)

        let base = documents.resolvingSymlinksInPath().path
        let full = url.resolvingSymlinksInPath().path
        let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : url.lastPathComponent
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

        try fm.moveItem(at: url, to: dest)
        try? rel.write(to: folder.appendingPathComponent(".origin"), atomically: true, encoding: .utf8)
        return LibraryTrashItem(folder: folder, url: dest, relativeOrigin: rel, deleted: Date(),
                                isDirectory: isDir, size: size(of: dest, isDirectory: isDir))
    }

    /// Puts the item back where it came from (or in Documents if that folder is gone).
    @discardableResult
    static func restore(_ item: LibraryTrashItem) throws -> URL {
        let fm = FileManager.default
        var target = documents.appendingPathComponent(item.relativeOrigin)
        if !fm.fileExists(atPath: target.deletingLastPathComponent().path) {
            target = documents.appendingPathComponent(item.name)
        }
        target = unique(target)
        try fm.moveItem(at: item.url, to: target)
        try? fm.removeItem(at: item.folder)
        return target
    }

    static func deleteForever(_ item: LibraryTrashItem) {
        try? FileManager.default.removeItem(at: item.folder)
    }

    static func emptyAll() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Listing / housekeeping

    static func list() -> [LibraryTrashItem] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                   options: [])) ?? []
        var out: [LibraryTrashItem] = []
        for folder in folders {
            guard let item = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]))?.first else {
                try? fm.removeItem(at: folder)   // empty shell
                continue
            }
            let made = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            let rel = (try? String(contentsOf: folder.appendingPathComponent(".origin"), encoding: .utf8)) ?? item.lastPathComponent
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            out.append(LibraryTrashItem(folder: folder, url: item, relativeOrigin: rel, deleted: made,
                                        isDirectory: isDir, size: size(of: item, isDirectory: isDir)))
        }
        return out.sorted { $0.deleted > $1.deleted }
    }

    /// Permanently removes anything older than the retention window.
    static func purgeExpired() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey], options: [])) ?? []
        for f in folders {
            let made = (try? f.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            if made < cutoff { try? fm.removeItem(at: f) }
        }
    }

    // MARK: Helpers

    private static func size(of url: URL, isDirectory: Bool) -> Int64 {
        if isDirectory { return LibraryStore.footprint(of: url) }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

// MARK: - Trash screen

struct LibraryTrashView: View {
    var onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [LibraryTrashItem] = []
    @State private var loaded = false
    @State private var confirmEmpty = false

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty && loaded {
                    VStack(spacing: 10) {
                        LibraryIconTile(symbol: "trash", side: 56)
                        Text("Trash is empty").font(.headline).foregroundColor(.white)
                        Text("Deleted items stay here for \(LibraryTrash.retentionDays) days.")
                            .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(items) { item in row(item) }
                        if !items.isEmpty {
                            Text("Items are deleted automatically after \(LibraryTrash.retentionDays) days. Tap Restore to put an item back.")
                                .font(.footnote).foregroundColor(LibraryTheme.secondary)
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                }
            }
            .libraryBackground()
            .navigationTitle("Trash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Empty", role: .destructive) { confirmEmpty = true }
                        .foregroundColor(items.isEmpty ? LibraryTheme.secondary : LibraryTheme.danger)
                        .disabled(items.isEmpty)
                }
            }
            .confirmationDialog("Permanently delete \(items.count) item\(items.count == 1 ? "" : "s")?",
                                isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("Empty Trash", role: .destructive) {
                    LibraryTrash.emptyAll(); onChange(); refresh()
                }
            } message: { Text("This can't be undone.") }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .task { refresh() }
    }

    private func row(_ item: LibraryTrashItem) -> some View {
        let entry = LibraryEntry(url: item.url, isDirectory: item.isDirectory, size: item.size, modified: item.deleted)
        return HStack(spacing: 14) {
            LibraryTile(entry: entry, side: 46, iconSize: 19, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 16, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Text("From \(item.originFolder)")
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1).truncationMode(.head)
                Text("\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)), deleted \(item.deleted.formatted(.relative(presentation: .named)))")
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { restore(item) } label: {
                Text("Restore")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Capsule().fill(LibraryTheme.tile))
            }
            .buttonStyle(.plain)
        }
        .contextMenu {
            Button { restore(item) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
            Button(role: .destructive) {
                LibraryTrash.deleteForever(item); items.removeAll { $0.id == item.id }; onChange()
            } label: { Label("Delete Forever", systemImage: "xmark.bin") }
        }
        .listRowBackground(LibraryRowBackground())
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                LibraryTrash.deleteForever(item); items.removeAll { $0.id == item.id }; onChange()
            } label: { Label("Delete", systemImage: "xmark.bin") }
            .tint(LibraryTheme.danger)
        }
        .swipeActions(edge: .leading) {
            Button {
                restore(item)
            } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
            .tint(LibraryTheme.accent)
        }
    }

    private func restore(_ item: LibraryTrashItem) {
        _ = try? LibraryTrash.restore(item)
        items.removeAll { $0.id == item.id }
        onChange()
    }

    private func refresh() {
        Task {
            let list = await Task.detached(priority: .userInitiated) { LibraryTrash.list() }.value
            items = list
            loaded = true
        }
    }
}
