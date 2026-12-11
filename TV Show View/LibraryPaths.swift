//
//  LibraryPaths.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  LibraryFolderPicker.swift
//  Shared by TV Shows + Movies.
//  • LibraryPaths        – Documents-relative path helpers
//  • LibraryFolderStore  – persisted list of selected folders (one folder = one show / one movie)
//  • LibraryFolderPickerView – multi-select folder picker inside the app's Documents
//  • TopViewController   – finds the VC to present the VLC player from
//

import SwiftUI
import UIKit

// MARK: - Paths

enum LibraryPaths {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "webm"]

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Relative to Documents, so it survives the container path changing between installs/updates.
    static func relativePath(for url: URL) -> String {
        let docs = documentsURL.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        return p.hasPrefix(docs + "/") ? String(p.dropFirst(docs.count + 1)) : ""
    }

    static func url(forRelative rel: String) -> URL {
        documentsURL.appendingPathComponent(rel, isDirectory: true)
    }

    /// Same as `url(forRelative:)` but for a file (rebuilt from the *current* container path).
    static func fileURL(forRelative rel: String) -> URL {
        documentsURL.appendingPathComponent(rel, isDirectory: false)
    }
}

// MARK: - Library kind (what the user is adding)

enum MediaKind: String, CaseIterable, Identifiable {
    case movie, tvShow
    var id: String { rawValue }
    var title: String { self == .movie ? "Movies" : "TV Shows" }
    var singular: String { self == .movie ? "Movie" : "TV Show" }
    var symbol: String { self == .movie ? "film.fill" : "tv.fill" }

    private var rootKey: String { "library.root.\(rawValue)" }

    /// The folder the user chose as this library's home, e.g. Documents/TV Show (relative to Documents).
    var savedRoot: String? {
        get { UserDefaults.standard.string(forKey: rootKey) }
        nonmutating set {
            if let v = newValue { UserDefaults.standard.set(v, forKey: rootKey) }
            else { UserDefaults.standard.removeObject(forKey: rootKey) }
        }
    }
}

// MARK: - Missing-file alert

enum PlaybackAlert {
    @MainActor
    static func fileMissing(_ name: String) {
        guard let top = TopViewController.find() else { return }
        let alert = UIAlertController(
            title: "File Not Found",
            message: "\"\(name)\" is no longer in the app's Documents folder. Refresh the library or re-add the folder.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }
}

// MARK: - Store base (list of selected folders)

@MainActor
class LibraryFolderStore: ObservableObject {
    /// Documents-relative paths of every folder the user added.
    @Published private(set) var folders: [String]
    @Published var isScanning = false

    private let defaultsKey: String

    init(defaultsKey: String) {
        self.defaultsKey = defaultsKey
        self.folders = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
    }

    var folderURLs: [(rel: String, url: URL)] {
        folders.map { ($0, LibraryPaths.url(forRelative: $0)) }
    }

    func add(_ urls: [URL]) {
        var changed = false
        for u in urls {
            let rel = LibraryPaths.relativePath(for: u)
            guard !rel.isEmpty, !folders.contains(rel) else { continue }
            folders.append(rel)
            changed = true
        }
        guard changed else { return }
        persist()
        rescan()
    }

    func remove(_ rel: String) {
        folders.removeAll { $0 == rel }
        persist()
        rescan()
    }

    /// Subclasses rebuild their items from `folderURLs`.
    func rescan() {}

    private func persist() {
        UserDefaults.standard.set(folders, forKey: defaultsKey)
    }
}

// MARK: - Top view controller

enum TopViewController {
    @MainActor
    static func find() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

// MARK: - Multi-select folder picker

struct LibraryFolderPickerView: View {
    /// Relative paths already in the library (shown as "Added", not selectable).
    let existing: Set<String>
    var startFolder: URL = LibraryPaths.documentsURL
    var onChangeLocation: (() -> Void)? = nil
    let onAdd: ([URL]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var path: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            LibraryFolderLevelView(folder: startFolder, isRoot: true,
                                   existing: existing, selected: $selected,
                                   onChangeLocation: onChangeLocation, onConfirm: confirm)
                .navigationDestination(for: URL.self) { url in
                    LibraryFolderLevelView(folder: url, isRoot: false,
                                           existing: existing, selected: $selected,
                                           onChangeLocation: nil, onConfirm: confirm)
                }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    private func confirm() {
        let urls = selected.sorted().map { LibraryPaths.url(forRelative: $0) }
        guard !urls.isEmpty else { return }
        onAdd(urls)
        dismiss()
    }
}

private struct LibraryFolderLevelView: View {
    struct Row: Identifiable {
        let url: URL
        let rel: String
        let videoCount: Int
        var id: String { rel }
    }

    let folder: URL
    let isRoot: Bool
    let existing: Set<String>
    @Binding var selected: Set<String>
    let onChangeLocation: (() -> Void)?
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = []
    @State private var loaded = false

    /// Rels in this level that can still be selected (not already in the library).
    private var selectableRels: [String] {
        var result: [String] = []
        for row in rows where !existing.contains(row.rel) {
            result.append(row.rel)
        }
        return result
    }

    private var allSelected: Bool {
        let rels = selectableRels
        guard !rels.isEmpty else { return false }
        return rels.allSatisfy { selected.contains($0) }
    }

    private func toggleAll() {
        let rels = Set(selectableRels)
        if allSelected {
            selected.subtract(rels)
        } else {
            selected.formUnion(rels)
        }
    }

    var body: some View {
        List {
            if loaded && rows.isEmpty {
                Text("No subfolders")
                    .foregroundColor(.white.opacity(0.5))
                    .listRowBackground(Color.clear)
            }
            ForEach(rows) { row in
                rowView(row)
                    .listRowBackground(Color.white.opacity(0.06))
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppHeaderTheme.backgroundView() }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            if isRoot, let onChangeLocation {
                ToolbarItem(placement: .bottomBar) {
                    Button { onChangeLocation() } label: {
                        Label("Change Location", systemImage: "folder.badge.gearshape")
                    }
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button(allSelected ? "Deselect All" : "Select All") { toggleAll() }
                    .disabled(selectableRels.isEmpty)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(selected.isEmpty ? "Add" : "Add (\(selected.count))") { onConfirm() }
                    .fontWeight(.semibold)
                    .disabled(selected.isEmpty)
            }
        }
        .task { await load() }
    }

    private func rowView(_ row: Row) -> some View {
        let added = existing.contains(row.rel)
        let isOn = selected.contains(row.rel)
        return HStack(spacing: 12) {
            Button {
                if isOn { selected.remove(row.rel) } else { selected.insert(row.rel) }
            } label: {
                Image(systemName: added || isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundColor(added ? .white.opacity(0.25) : (isOn ? MediaStyle.accent : .white.opacity(0.4)))
            }
            .buttonStyle(.borderless)
            .disabled(added)

            NavigationLink(value: row.url) {
                HStack {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(MediaStyle.soft)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MediaStyle.tile))
                    Text(row.url.lastPathComponent).foregroundColor(.white).lineLimit(1)
                    Spacer()
                    if added {
                        Text("Added")
                            .font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.35))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    } else if row.videoCount > 0 {
                        Text("\(row.videoCount) video\(row.videoCount == 1 ? "" : "s")")
                            .font(.caption.weight(.semibold)).foregroundColor(MediaStyle.soft)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(MediaStyle.accent.opacity(0.18)))
                    }
                }
            }
        }
    }

    private func load() async {
        let target = folder
        let result: [Row] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let items = (try? fm.contentsOfDirectory(
                at: target, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
            return items
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { dir in
                    var n = 0
                    if let en = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for case let u as URL in en where LibraryPaths.videoExtensions.contains(u.pathExtension.lowercased()) { n += 1 }
                    }
                    return Row(url: dir, rel: LibraryPaths.relativePath(for: dir), videoCount: n)
                }
        }.value
        rows = result
        loaded = true
    }
}

// MARK: - Library location chooser (single folder, e.g. Documents/TV Show)

struct LibraryRootPickerView: View {
    let kind: MediaKind
    let onSelect: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var path: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            LibraryRootLevelView(folder: LibraryPaths.documentsURL, isRoot: true, kind: kind,
                                 onPick: onSelect, onCancel: { dismiss() })
                .navigationDestination(for: URL.self) { url in
                    LibraryRootLevelView(folder: url, isRoot: false, kind: kind,
                                         onPick: onSelect, onCancel: { dismiss() })
                }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }
}

private struct LibraryRootLevelView: View {
    let folder: URL
    let isRoot: Bool
    let kind: MediaKind
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    @State private var rows: [URL] = []
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                ForEach(rows, id: \.self) { url in
                    NavigationLink(value: url) {
                        HStack {
                            Image(systemName: "folder.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(MediaStyle.soft)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MediaStyle.tile))
                            Text(url.lastPathComponent).foregroundColor(.white).lineLimit(1)
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
                if loaded && rows.isEmpty {
                    Text("No subfolders")
                        .foregroundColor(.white.opacity(0.5))
                        .listRowBackground(Color.clear)
                }
            } header: {
                Text(isRoot ? "Open the folder that holds your \(kind.title), then tap Use This Folder."
                            : "Tap Use This Folder to list everything inside \(folder.lastPathComponent).")
                    .textCase(nil)
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppHeaderTheme.backgroundView() }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onCancel() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Use This Folder") { onPick(folder) }
                    .fontWeight(.semibold)
                    .disabled(isRoot)   // Documents itself isn't a valid library folder
            }
        }
        .task {
            let target = folder
            rows = await Task.detached(priority: .userInitiated) {
                let items = (try? FileManager.default.contentsOfDirectory(
                    at: target, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                return items
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }.value
            loaded = true
        }
    }
}
