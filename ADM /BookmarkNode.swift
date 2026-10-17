//
//  BrowserBookmarks.swift
//  Grim
//
//  Bookmarks for the in-app browser, split out of BrowserSettingsView.swift:
//  model, tree helpers, store methods, Netscape-HTML import and the folder page
//  (with a Select mode to move / delete several items at once).
//
//  Requires iOS 17+.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Models

/// A bookmark (url != nil) or a folder (url == nil, holds children).
struct BookmarkNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: URL? = nil
    var children: [BookmarkNode] = []
    var date = Date()

    var isFolder: Bool { url == nil }
}

struct BookmarkFolderOption: Identifiable {
    let id: UUID
    let path: String
}

// MARK: - Bookmark tree helpers

extension Array where Element == BookmarkNode {
    func find(id: UUID) -> BookmarkNode? {
        for node in self {
            if node.id == id { return node }
            if node.isFolder, let hit = node.children.find(id: id) { return hit }
        }
        return nil
    }

    @discardableResult
    mutating func mutate(id: UUID, _ body: (inout BookmarkNode) -> Void) -> Bool {
        for i in indices {
            if self[i].id == id { body(&self[i]); return true }
            if self[i].isFolder, self[i].children.mutate(id: id, body) { return true }
        }
        return false
    }

    mutating func extract(id: UUID) -> BookmarkNode? {
        if let i = firstIndex(where: { $0.id == id }) { return remove(at: i) }
        for i in indices where self[i].isFolder {
            if let hit = self[i].children.extract(id: id) { return hit }
        }
        return nil
    }

    func containsURL(_ url: URL) -> Bool {
        contains { $0.url == url || ($0.isFolder && $0.children.containsURL(url)) }
    }

    mutating func removeURL(_ url: URL) {
        removeAll { $0.url == url }
        for i in indices where self[i].isFolder { self[i].children.removeURL(url) }
    }

    var urlCount: Int { reduce(0) { $0 + ($1.isFolder ? $1.children.urlCount : 1) } }
    var folderCount: Int { reduce(0) { $0 + ($1.isFolder ? 1 + $1.children.folderCount : 0) } }
}

// MARK: - Store: bookmarks

extension BrowserSettingsStore {
    func node(id: UUID) -> BookmarkNode? { bookmarks.find(id: id) }

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.containsURL(url)
    }

    func toggleBookmark(url: URL, title: String?) {
        if bookmarks.containsURL(url) {
            bookmarks.removeURL(url)
        } else {
            let name = (title?.isEmpty == false ? title! : url.host) ?? url.absoluteString
            add(BookmarkNode(title: name, url: url), to: nil)
        }
    }

    func add(_ node: BookmarkNode, to folderID: UUID?) {
        if let folderID {
            bookmarks.mutate(id: folderID) { $0.children.insert(node, at: 0) }
        } else {
            bookmarks.insert(node, at: 0)
        }
    }

    func remove(id: UUID) { _ = bookmarks.extract(id: id) }

    func rename(id: UUID, to title: String) {
        bookmarks.mutate(id: id) { $0.title = title }
    }

    func move(id: UUID, to folderID: UUID?) {
        guard id != folderID, let node = bookmarks.find(id: id) else { return }
        // A folder can't be moved into itself or one of its own subfolders.
        if node.isFolder, let folderID, node.children.find(id: folderID) != nil { return }
        guard let moved = bookmarks.extract(id: id) else { return }
        add(moved, to: folderID)
    }

    /// Every folder as a "A / B" path, optionally leaving out one folder's subtree.
    func folderOptions(excluding excluded: UUID?) -> [BookmarkFolderOption] {
        var out: [BookmarkFolderOption] = []
        func walk(_ nodes: [BookmarkNode], prefix: String) {
            for n in nodes where n.isFolder && n.id != excluded {
                let path = prefix.isEmpty ? n.title : "\(prefix) / \(n.title)"
                out.append(BookmarkFolderOption(id: n.id, path: path))
                walk(n.children, prefix: path)
            }
        }
        walk(bookmarks, prefix: "")
        return out
    }

    @discardableResult
    func importBookmarks(_ nodes: [BookmarkNode]) -> (bookmarks: Int, folders: Int) {
        guard !nodes.isEmpty else { return (0, 0) }
        bookmarks.insert(BookmarkNode(title: "Imported Bookmarks", children: nodes), at: 0)
        return (nodes.urlCount, nodes.folderCount)
    }

    /// Changes a bookmark's title and address (folders only take a new title).
    func update(id: UUID, title: String, url: URL) {
        bookmarks.mutate(id: id) {
            $0.title = title
            if $0.url != nil { $0.url = url }
        }
    }

    // MARK: Batch edits (one save per operation)

    /// Removes several bookmarks / folders at once.
    func remove(ids: Set<UUID>) {
        var tree = bookmarks
        for id in ids { _ = tree.extract(id: id) }
        bookmarks = tree
    }

    /// Moves several bookmarks / folders into a folder (nil = top level), keeping their order.
    /// A folder is never moved into itself or one of its own subfolders.
    func move(ids: [UUID], to folderID: UUID?) {
        var tree = bookmarks
        var moved: [BookmarkNode] = []
        for id in ids {
            guard id != folderID, let node = tree.find(id: id) else { continue }
            if node.isFolder, let folderID, node.children.find(id: folderID) != nil { continue }
            if let extracted = tree.extract(id: id) { moved.append(extracted) }
        }
        guard !moved.isEmpty else { return }
        if let folderID {
            let inserted = tree.mutate(id: folderID, { $0.children.insert(contentsOf: moved, at: 0) })
            if !inserted { tree.insert(contentsOf: moved, at: 0) }
        } else {
            tree.insert(contentsOf: moved, at: 0)
        }
        bookmarks = tree
    }
}

// MARK: - Bookmark HTML import (Netscape format: Safari, Chrome, Firefox, Edge)

enum BookmarkHTMLParser {
    private struct Frame {
        var name: String?
        var children: [BookmarkNode] = []
    }

    static func parse(_ html: String) -> [BookmarkNode] {
        let pattern = #"<DL[^>]*>|</DL\s*>|<H3[^>]*>(.*?)</H3\s*>|<A\s[^>]*?HREF\s*=\s*["']([^"']*)["'][^>]*>(.*?)</A\s*>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }

        var stack = [Frame(name: nil)]
        var pendingFolder: String?

        func pop() {
            guard stack.count > 1 else { return }
            let frame = stack.removeLast()
            if let name = frame.name {
                stack[stack.count - 1].children.append(BookmarkNode(title: name, children: frame.children))
            } else {
                // An unnamed <DL> (e.g. the root list) is transparent.
                stack[stack.count - 1].children.append(contentsOf: frame.children)
            }
        }

        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range).lowercased()
            if token.hasPrefix("</dl") {
                pop()
            } else if token.hasPrefix("<dl") {
                stack.append(Frame(name: pendingFolder))
                pendingFolder = nil
            } else if token.hasPrefix("<h3") {
                let name = clean(ns.substring(with: match.range(at: 1)))
                pendingFolder = name.isEmpty ? "Untitled Folder" : name
            } else if token.hasPrefix("<a") {
                let href = decode(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                var title = clean(ns.substring(with: match.range(at: 3)))
                if title.isEmpty { title = url.host ?? href }
                stack[stack.count - 1].children.append(BookmarkNode(title: title, url: url))
            }
        }
        while stack.count > 1 { pop() }
        return stack[0].children
    }

    private static func clean(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decode(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Bookmark import (file picker + result alert)

struct BookmarkImportModifier: ViewModifier {
    @Binding var isPresented: Bool
    @State private var message: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.html, .plainText]) { result in
                handle(result)
            }
            .alert("Import Bookmarks", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
    }

    private func handle(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            message = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                message = "Couldn't read that file."
                return
            }
            let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let nodes = BookmarkHTMLParser.parse(html)
            if nodes.urlCount == 0 {
                message = "No bookmarks were found in that file."
            } else {
                let r = BrowserSettingsStore.shared.importBookmarks(nodes)
                let folderText = r.folders == 1 ? "1 folder" : "\(r.folders) folders"
                message = "Imported \(r.bookmarks) bookmark\(r.bookmarks == 1 ? "" : "s") in \(folderText) into \"Imported Bookmarks\"."
            }
        }
    }
}

extension View {
    func bookmarkImporter(isPresented: Binding<Bool>) -> some View {
        modifier(BookmarkImportModifier(isPresented: isPresented))
    }
}

// MARK: - Bookmarks Page (recursive: one page per folder)

struct BrowserBookmarksPage: View {
    let folderID: UUID?
    let onOpen: (URL) -> Void

    init(folderID: UUID?, onOpen: @escaping (URL) -> Void) {
        self.folderID = folderID
        self.onOpen = onOpen
    }

    @ObservedObject private var store = BrowserSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    private enum FolderPrompt { case new, rename(UUID) }

    @State private var showImport = false
    @State private var showPrompt = false
    @State private var promptKind: FolderPrompt = .new
    @State private var promptText = ""
    @State private var showDeleteConfirm = false
    @State private var deleteTarget: BookmarkNode?
    @State private var editTarget: BookmarkNode?

    // Multi-select
    @State private var isSelecting = false
    @State private var selection = Set<UUID>()
    @State private var showDeleteSelected = false

    private var title: String {
        folderID.flatMap { store.node(id: $0)?.title } ?? "Bookmarks"
    }

    /// Folders first, then bookmarks; stored order kept within each group.
    private var nodes: [BookmarkNode] {
        let raw = folderID.map { store.node(id: $0)?.children ?? [] } ?? store.bookmarks
        return raw.filter { $0.isFolder } + raw.filter { !$0.isFolder }
    }

    private var eyebrow: String {
        if isSelecting { return "\(selection.count) SELECTED" }
        return folderID == nil ? "BROWSER · BOOKMARKS" : "BOOKMARKS · FOLDER"
    }

    var body: some View {
        BSScreen(
            eyebrow: eyebrow,
            title: title,
            onBack: { dismiss() },
            trailing: {
                if isSelecting {
                    Button("Done") { endSelecting() }
                        .font(.system(size: 17, weight: .semibold))
                } else {
                    Button { showImport = true } label: { Image(systemName: "square.and.arrow.down") }
                    Button { startNewFolder() } label: { Image(systemName: "folder.badge.plus") }
                    if !nodes.isEmpty {
                        Button("Select") { beginSelecting() }
                            .font(.system(size: 17))
                    }
                }
            },
            content: {
                if nodes.isEmpty {
                    BSEmpty(symbol: folderID == nil ? "bookmark.fill" : "folder.fill",
                            text: folderID == nil ? "No bookmarks yet" : "This folder is empty")
                } else {
                    BSCard {
                        ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                            if index > 0 { BSDivider() }
                            if isSelecting {
                                selectableRow(node)
                            } else if node.isFolder {
                                folderRow(node)
                            } else {
                                bookmarkRow(node)
                            }
                        }
                    }
                }
            }
        )
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar }
        }
        .bookmarkImporter(isPresented: $showImport)
        .sheet(item: $editTarget) { node in
            BookmarkEditSheet(node: node, folderID: folderID)
        }
        .alert(promptTitle, isPresented: $showPrompt) {
            TextField("Folder name", text: $promptText)
            Button("Save") { commitPrompt() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete \"\(deleteTarget?.title ?? "folder")\" and everything in it?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let target = deleteTarget { store.remove(id: target.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            deleteSelectedTitle,
            isPresented: $showDeleteSelected,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deleteSelected() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Rows

    private func folderRow(_ node: BookmarkNode) -> some View {
        let marks = node.children.urlCount
        return NavigationLink {
            BrowserBookmarksPage(folderID: node.id, onOpen: onOpen)
        } label: {
            BSNavRow(symbol: "folder.fill", color: BS.purple, title: node.title,
                     subtitle: "\(marks) bookmark\(marks == 1 ? "" : "s")")
        }
        .buttonStyle(BSRowButtonStyle())
        .contextMenu {
            Button { beginSelecting(with: node.id) } label: { Label("Select", systemImage: "checkmark.circle") }
            Button { startRename(node) } label: { Label("Rename", systemImage: "pencil") }
            moveMenu(for: node)
            Button(role: .destructive) {
                deleteTarget = node
                if node.children.isEmpty { store.remove(id: node.id) } else { showDeleteConfirm = true }
            } label: { Label("Delete Folder", systemImage: "trash") }
        }
    }

    private func bookmarkLabel(_ node: BookmarkNode) -> some View {
        HStack(spacing: 12) {
            BSLetterTile(url: node.url)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(node.url?.host ?? "")
                    .font(.system(size: 12))
                    .foregroundColor(BS.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bookmarkRow(_ node: BookmarkNode) -> some View {
        Button {
            if let url = node.url { onOpen(url) }
        } label: {
            bookmarkLabel(node)
        }
        .buttonStyle(BSRowButtonStyle())
        .contextMenu {
            Button { editTarget = node } label: { Label("Edit", systemImage: "pencil") }
            Button { beginSelecting(with: node.id) } label: { Label("Select", systemImage: "checkmark.circle") }
            moveMenu(for: node)
            if let url = node.url {
                Button { UIPasteboard.general.string = url.absoluteString } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
            }
            Button(role: .destructive) { store.remove(id: node.id) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// Row shown while selecting: tap toggles, folders don't open.
    private func selectableRow(_ node: BookmarkNode) -> some View {
        let on = selection.contains(node.id)
        let marks = node.children.urlCount
        return Button { toggle(node.id) } label: {
            HStack(spacing: 0) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundColor(on ? BS.link : BS.tertiary)
                    .padding(.leading, 14)
                if node.isFolder {
                    BSNavRow(symbol: "folder.fill", color: BS.purple, title: node.title,
                             subtitle: "\(marks) bookmark\(marks == 1 ? "" : "s")", showsChevron: false)
                } else {
                    bookmarkLabel(node)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? BS.link.opacity(0.10) : Color.clear)
        }
        .buttonStyle(BSRowButtonStyle())
    }

    @ViewBuilder private func moveMenu(for node: BookmarkNode) -> some View {
        let options = store.folderOptions(excluding: node.isFolder ? node.id : nil)
            .filter { $0.id != folderID }
        if folderID != nil || !options.isEmpty {
            Menu {
                if folderID != nil {
                    Button("Top Level") { store.move(id: node.id, to: nil) }
                }
                ForEach(options) { option in
                    Button(option.path) { store.move(id: node.id, to: option.id) }
                }
            } label: {
                Label("Move To…", systemImage: "folder")
            }
        }
    }

    // MARK: Selection

    private var selectionBar: some View {
        let hasSelection = !selection.isEmpty
        let allSelected = !nodes.isEmpty && selection.count == nodes.count
        let targets = moveTargets
        let canMove = hasSelection && !(folderID == nil && targets.isEmpty)

        return HStack(spacing: 6) {
            barButton(allSelected ? "Deselect All" : "Select All",
                      symbol: allSelected ? "circle" : "checkmark.circle") {
                selection = allSelected ? [] : Set(nodes.map(\.id))
            }

            Menu {
                if folderID != nil {
                    Button("Top Level") { moveSelected(to: nil) }
                }
                ForEach(targets) { option in
                    Button(option.path) { moveSelected(to: option.id) }
                }
            } label: {
                barLabel("Move", symbol: "folder", color: BS.link)
            }
            .disabled(!canMove)
            .opacity(canMove ? 1 : 0.4)

            barButton("Delete", symbol: "trash", color: BS.red) { showDeleteSelected = true }
                .disabled(!hasSelection)
                .opacity(hasSelection ? 1 : 0.4)
        }
        .padding(8)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: BS.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: BS.radius, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func barLabel(_ title: String, symbol: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .foregroundColor(color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func barButton(_ title: String, symbol: String, color: Color = BS.link,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, symbol: symbol, color: color) }
            .buttonStyle(.plain)
    }

    /// Folders the selection can go into: not this folder, not a selected folder, and
    /// nothing inside a selected folder.
    private var moveTargets: [BookmarkFolderOption] {
        var blocked = Set<UUID>()
        func block(_ node: BookmarkNode) {
            guard node.isFolder else { return }
            blocked.insert(node.id)
            for child in node.children { block(child) }
        }
        for id in selection {
            if let node = store.node(id: id) { block(node) }
        }
        return store.folderOptions(excluding: nil)
            .filter { $0.id != folderID && !blocked.contains($0.id) }
    }

    private var deleteSelectedTitle: String {
        let n = selection.count
        let hasFolder = selection.contains { store.node(id: $0)?.isFolder == true }
        let noun = "\(n) item\(n == 1 ? "" : "s")"
        return hasFolder ? "Delete \(noun) and everything in the selected folders?" : "Delete \(noun)?"
    }

    private func beginSelecting(with id: UUID? = nil) {
        UISelectionFeedbackGenerator().selectionChanged()
        if let id { selection = [id] } else { selection = [] }
        withAnimation(.easeInOut(duration: 0.2)) { isSelecting = true }
    }

    private func endSelecting() {
        withAnimation(.easeInOut(duration: 0.2)) { isSelecting = false }
        selection.removeAll()
    }

    private func toggle(_ id: UUID) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func moveSelected(to target: UUID?) {
        let ordered = nodes.map(\.id).filter { selection.contains($0) }
        store.move(ids: ordered, to: target)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        endSelecting()
    }

    private func deleteSelected() {
        store.remove(ids: selection)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        endSelecting()
    }

    // MARK: Folder prompt

    private var promptTitle: String {
        if case .rename = promptKind { return "Rename Folder" }
        return "New Folder"
    }

    private func startNewFolder() {
        promptKind = .new
        promptText = ""
        showPrompt = true
    }

    private func startRename(_ node: BookmarkNode) {
        promptKind = .rename(node.id)
        promptText = node.title
        showPrompt = true
    }

    private func commitPrompt() {
        let name = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch promptKind {
        case .new:
            store.add(BookmarkNode(title: name), to: folderID)
        case .rename(let id):
            store.rename(id: id, to: name)
        }
    }
}


// MARK: - Edit Bookmark

/// Title, address and folder of one bookmark.
struct BookmarkEditSheet: View {
    let node: BookmarkNode
    /// The folder the bookmark is in right now (nil = top level).
    let folderID: UUID?

    @ObservedObject private var store = BrowserSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var urlText: String
    @State private var targetFolder: UUID?

    init(node: BookmarkNode, folderID: UUID?) {
        self.node = node
        self.folderID = folderID
        _title = State(initialValue: node.title)
        _urlText = State(initialValue: node.url?.absoluteString ?? "")
        _targetFolder = State(initialValue: folderID)
    }

    /// Accepts "example.com" too; only http(s) addresses are allowed.
    private var parsedURL: URL? {
        var text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Title", text: $title)
                        .autocorrectionDisabled()
                }

                Section {
                    TextField("https://example.com", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .monospaced))
                } header: {
                    Text("Address")
                } footer: {
                    if !urlText.isEmpty && parsedURL == nil {
                        Text("Enter a valid web address (http or https).")
                            .foregroundColor(.orange)
                    }
                }

                Section("Folder") {
                    Picker("Folder", selection: $targetFolder) {
                        Text("Top Level").tag(UUID?.none)
                        ForEach(store.folderOptions(excluding: nil)) { option in
                            Text(option.path).tag(UUID?.some(option.id))
                        }
                    }
                }
            }
            .navigationTitle("Edit Bookmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(parsedURL == nil)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let url = parsedURL else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        store.update(id: node.id, title: trimmed.isEmpty ? (url.host ?? url.absoluteString) : trimmed, url: url)
        if targetFolder != folderID { store.move(id: node.id, to: targetFolder) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}
