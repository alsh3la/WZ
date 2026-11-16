//
//  LibraryMovePicker.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  LibraryMovePicker.swift
//  Library tab: move/copy picker, terminal bridge, GitHub clone bridge.
//
//  Part of the Library tab split (FileManager.swift, LibraryTile.swift,
//  LibraryFolderView.swift, LibraryMovePicker.swift).
//

import SwiftUI

// MARK: - Move picker

/// Sheet for choosing a destination folder. Browses folders only; the items
/// being moved (and therefore their descendants) are hidden so a folder can't
/// be moved into itself.
struct LibraryMovePicker: View {
    enum Mode { case move, copy, extract }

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
        mode != .move || items.contains { !Self.same($0.deletingLastPathComponent(), current) }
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
                    Text(mode == .extract ? "Extract Here"
                         : "\(mode == .copy ? "Copy" : "Move") \(items.count == 1 ? "Item" : "\(items.count) Items") Here")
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
