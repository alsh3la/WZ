//
//  GoogleDrive.swift
//  Google Drive browser + downloader for the Library Cloud view.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

struct DriveItem: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    let size: String?
    let modifiedTime: String?
    let thumbnailLink: String?

    var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }
    var isGoogleDoc: Bool { mimeType.hasPrefix("application/vnd.google-apps.") && !isFolder }

    /// Export format for native Google files (mime, extension).
    var export: (mime: String, ext: String)? {
        switch mimeType {
        case "application/vnd.google-apps.document":
            return ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx")
        case "application/vnd.google-apps.spreadsheet":
            return ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx")
        case "application/vnd.google-apps.presentation":
            return ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx")
        case "application/vnd.google-apps.drawing":
            return ("application/pdf", "pdf")
        default: return nil
        }
    }

    var downloadable: Bool { isFolder || !isGoogleDoc || export != nil }

    var icon: String {
        if isFolder { return "folder.fill" }
        if isGoogleDoc { return "doc.richtext" }
        if mimeType.hasPrefix("video/") { return "film" }
        if mimeType.hasPrefix("audio/") { return "music.note" }
        if mimeType.hasPrefix("image/") { return "photo" }
        if mimeType == "application/zip" { return "doc.zipper" }
        if mimeType.hasPrefix("text/") { return "doc.text" }
        return "doc"
    }
}

// MARK: - API

enum GoogleDriveAPI {
    private static let base = "https://www.googleapis.com/drive/v3"

    static func check(_ resp: URLResponse, data: Data? = nil) throws {
        guard let http = resp as? HTTPURLResponse else { throw GoogleAuthError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            var msg = "Drive error (HTTP \(http.statusCode))"
            if let data,
               let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let e = o["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
            throw GoogleAuthError.server(msg)
        }
    }

    static func request(_ url: URL) async throws -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("Bearer \(try await GoogleAuth.shared.validToken())", forHTTPHeaderField: "Authorization")
        return r
    }

    static func list(parent: String) async throws -> [DriveItem] {
        struct Page: Decodable { let files: [DriveItem]; let nextPageToken: String? }
        var all: [DriveItem] = []
        var token: String?
        repeat {
            var c = URLComponents(string: base + "/files")!
            var q: [URLQueryItem] = [
                .init(name: "q", value: "'\(parent)' in parents and trashed = false"),
                .init(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,thumbnailLink)"),
                .init(name: "orderBy", value: "folder,name"),
                .init(name: "pageSize", value: "1000"),
                .init(name: "supportsAllDrives", value: "true"),
                .init(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let token { q.append(.init(name: "pageToken", value: token)) }
            c.queryItems = q
            let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
            try check(resp, data: data)
            let page = try JSONDecoder().decode(Page.self, from: data)
            all += page.files
            token = page.nextPageToken
        } while token != nil
        return all
    }

    /// Downloads a file, or a folder recursively, into `dir`.
    static func download(_ item: DriveItem, to dir: URL,
                         bytes: (@Sendable (Int64) -> Void)? = nil,
                         progress: @escaping @MainActor (String) -> Void) async throws {
        let safe = item.name.replacingOccurrences(of: "/", with: "-")

        if item.isFolder {
            let folder = LibraryStore.uniqueURL(dir.appendingPathComponent(safe, isDirectory: true))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for child in try await list(parent: item.id) where child.downloadable {
                try await download(child, to: folder, bytes: bytes, progress: progress)
            }
            return
        }

        await progress(item.name)

        var url: URL
        var fileName = safe
        if item.isGoogleDoc {
            guard let ex = item.export else { return }
            var c = URLComponents(string: base + "/files/\(item.id)/export")!
            c.queryItems = [.init(name: "mimeType", value: ex.mime)]
            url = c.url!
            if !fileName.lowercased().hasSuffix("." + ex.ext) { fileName += "." + ex.ext }
        } else {
            var c = URLComponents(string: base + "/files/\(item.id)")!
            c.queryItems = [.init(name: "alt", value: "media"),
                            .init(name: "supportsAllDrives", value: "true")]
            url = c.url!
        }

        // Exports have no known size, so they don't feed the byte counter.
        let (tmp, _) = try await fetch(try await request(url), bytes: item.isGoogleDoc ? nil : bytes)
        let dest = LibraryStore.uniqueURL(dir.appendingPathComponent(fileName))
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    // MARK: Upload

    static func createFolder(name: String, parent: String) async throws -> String {
        struct Created: Decodable { let id: String }
        var r = try await request(URL(string: base + "/files?supportsAllDrives=true&fields=id")!)
        r.httpMethod = "POST"
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [parent]
        ])
        let (data, resp) = try await URLSession.shared.data(for: r)
        try check(resp, data: data)
        return try JSONDecoder().decode(Created.self, from: data).id
    }

    /// Uploads a file, or a folder recursively, into Drive folder `parent`.
    /// `name` overrides the Drive name of the top-level file / folder (Rename / Keep Both on upload conflicts).
    static func upload(_ url: URL, to parent: String, name: String? = nil,
                       bytes: (@Sendable (Int64) -> Void)? = nil,
                       progress: @escaping @MainActor (String) -> Void) async throws {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

        if isDir {
            let newID = try await createFolder(name: name ?? url.lastPathComponent, parent: parent)
            let kids = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for k in kids { try await upload(k, to: newID, bytes: bytes, progress: progress) }
            return
        }

        await progress(name ?? url.lastPathComponent)
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        // 1) start resumable session
        var start = try await request(URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&supportsAllDrives=true")!)
        start.httpMethod = "POST"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: ["name": name ?? url.lastPathComponent, "parents": [parent]])
        let (sd, sr) = try await URLSession.shared.data(for: start)
        try check(sr, data: sd)
        guard let loc = (sr as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: loc) else { throw GoogleAuthError.badResponse }

        // 2) stream the file from disk
        var put = URLRequest(url: sessionURL)
        put.httpMethod = "PUT"
        put.setValue(mime, forHTTPHeaderField: "Content-Type")
        let (pd, pr) = try await send(put, file: url, bytes: bytes)
        try check(pr, data: pd)
    }
}

// MARK: - Local picker (upload from Library)

struct DriveLocalPicker: View {
    let onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var dir = LibraryStore.documents
    @State private var selected: Set<URL> = []

    private var entries: [LibraryEntry] { LibraryStore.entries(in: dir) }
    private var atRoot: Bool { dir == LibraryStore.documents }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: "Upload · Library", title: atRoot ? "Library" : dir.lastPathComponent)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                ForEach(entries) { e in
                    HStack(spacing: 14) {
                        Button { toggle(e) } label: {
                            Image(systemName: selected.contains(e.url) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected.contains(e.url) ? Color.white : LibraryTheme.secondary,
                                                 selected.contains(e.url) ? LibraryTheme.accent : Color.clear)
                        }
                        .buttonStyle(.plain)

                        Button {
                            if e.isDirectory { dir = e.url } else { toggle(e) }
                        } label: {
                            HStack(spacing: 14) {
                                LibraryTile(entry: e, side: 42, iconSize: 18, corner: 11)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(e.name).font(.system(size: 16, weight: .medium)).foregroundColor(.white).lineLimit(1)
                                    if !e.isDirectory {
                                        Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                                            .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                                if e.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if atRoot {
                        Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                    } else {
                        Button { dir = dir.deletingLastPathComponent() } label: {
                            Label("Back", systemImage: "chevron.left").foregroundColor(LibraryTheme.accent)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Upload (\(selected.count))") {
                        let picked = Array(selected)
                        dismiss()
                        onPick(picked)
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(LibraryTheme.accent)
                    .disabled(selected.isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func toggle(_ e: LibraryEntry) {
        if selected.contains(e.url) { selected.remove(e.url) } else { selected.insert(e.url) }
    }
}

// MARK: - View

struct LibraryDriveView: View {
    let directory: URL
    let onChange: () -> Void

    @ObservedObject private var auth = GoogleAuth.shared

    private struct Crumb: Hashable { let id: String; let name: String }

    @State private var stack: [Crumb] = []
    @State private var items: [DriveItem] = []
    @State private var loading = false
    @State private var signingIn = false
    @State private var busyText: String?
    @State private var errorText: String?
    @State private var showUploadImporter = false
    @State private var showLocalPicker = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    private var currentID: String { stack.last?.id ?? "root" }
    private var title: String { stack.last?.name ?? "Google Drive" }

    var body: some View {
        Group {
            if auth.isSignedIn { browser } else { signInView }
        }
        .libraryBackground()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if auth.isSignedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showLocalPicker = true } label: { Label("Upload from Library", systemImage: "square.grid.2x2") }
                        Button { showUploadImporter = true } label: { Label("Upload from Files", systemImage: "folder") }
                        Button { newFolderName = ""; showNewFolder = true } label: { Label("New Drive Folder", systemImage: "folder.badge.plus") }
                    } label: { toolbarIcon("arrow.up") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let mail = auth.email { Text(mail) }
                        if !stack.isEmpty {
                            Button { stack.removeLast() } label: { Label("Up", systemImage: "arrow.up.left") }
                        }
                        Button(role: .destructive) { auth.signOut(); items = []; stack = [] } label: {
                            Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: { toolbarIcon("person.fill") }
                }
            }
        }
        .task(id: "\(auth.isSignedIn)-\(currentID)") { await load() }
        .fileImporter(isPresented: $showUploadImporter,
                      allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            upload(urls, scoped: true)
        }
        .sheet(isPresented: $showLocalPicker) {
            DriveLocalPicker { urls in upload(urls, scoped: false) }
        }
        .alert("New Drive Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Error", isPresented: Binding(get: { errorText != nil },
                                             set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .overlay {
            if let busyText {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(busyText).font(.subheadline).foregroundColor(.white).lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .libraryCard()
                .padding(40)
            }
        }
        .allowsHitTesting(busyText == nil)
    }

    private func toolbarIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(LibraryTheme.bar))
    }

    // MARK: Sign in

    private var signInView: some View {
        VStack(alignment: .leading, spacing: 18) {
            LibraryHeader(eyebrow: "Cloud · Google Drive", title: "Google Drive")

            VStack(spacing: 16) {
                LibraryIconTile(symbol: "externaldrive.fill.badge.icloud", side: 64)
                Text("Connect Google Drive").font(.title3.bold()).foregroundColor(.white)
                Text("Browse, download and upload files between Drive and your Library.")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    signingIn = true
                    Task {
                        defer { signingIn = false }
                        do { try await auth.signIn() }
                        catch GoogleAuthError.cancelled {}
                        catch let e as NSError where e.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && e.code == 1 {}
                        catch { errorText = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        if signingIn { ProgressView().tint(.white) }
                        Text("Sign in with Google").fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(LibraryTheme.accent))
                }
                .buttonStyle(.plain)
                .disabled(signingIn)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .libraryCard()

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: Browser

    private var browser: some View {
        List {
            LibraryHeader(eyebrow: stack.isEmpty ? "Cloud · Google Drive" : "Google Drive · Folder", title: title)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            if loading && items.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else if items.isEmpty {
                Text("Empty folder")
                    .foregroundColor(LibraryTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }

            ForEach(items) { item in
                Button { tap(item) } label: {
                    HStack(spacing: 14) {
                        LibraryIconTile(symbol: item.icon, side: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(.system(size: 16, weight: .medium))
                                .foregroundColor(item.downloadable ? .white : LibraryTheme.secondary).lineLimit(1)
                            if let s = item.size, let n = Int64(s) {
                                Text(ByteCountFormatter.string(fromByteCount: n, countStyle: .file))
                                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                            } else if item.isGoogleDoc {
                                Text(item.export != nil ? "Google file · exports as .\(item.export!.ext)" : "Not downloadable")
                                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if item.isFolder {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
                        } else if item.downloadable {
                            Image(systemName: "arrow.down.circle").foregroundColor(LibraryTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(LibraryRowBackground())
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                .contextMenu {
                    if item.downloadable {
                        Button { download(item) } label: {
                            Label(item.isFolder ? "Download Folder" : "Download", systemImage: "arrow.down.circle")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await load() }
    }

    // MARK: Actions

    private func tap(_ item: DriveItem) {
        if item.isFolder { stack.append(Crumb(id: item.id, name: item.name)) }
        else if item.downloadable { download(item) }
    }

    private func load() async {
        guard auth.isSignedIn else { return }
        loading = true
        defer { loading = false }
        do { items = try await GoogleDriveAPI.list(parent: currentID) }
        catch is CancellationError {}
        catch { errorText = error.localizedDescription }
    }

    private func upload(_ urls: [URL], scoped: Bool) {
        let parent = currentID
        busyText = "Uploading…"
        Task {
            do {
                for (i, u) in urls.enumerated() {
                    let ok = scoped && u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await GoogleDriveAPI.upload(u, to: parent) { name in
                        busyText = "Uploading \(name) (\(i + 1)/\(urls.count))…"
                    }
                }
                busyText = nil
            } catch {
                busyText = nil
                errorText = error.localizedDescription
            }
            await load()
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let parent = currentID
        busyText = "Creating folder…"
        Task {
            do { _ = try await GoogleDriveAPI.createFolder(name: name, parent: parent); busyText = nil }
            catch { busyText = nil; errorText = error.localizedDescription }
            await load()
        }
    }

    private func download(_ item: DriveItem) {
        busyText = "Downloading \(item.name)…"
        let dir = directory
        Task {
            do {
                try await GoogleDriveAPI.download(item, to: dir) { name in busyText = "Downloading \(name)…" }
                busyText = nil
                onChange()
                NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
            } catch {
                busyText = nil
                errorText = error.localizedDescription
                onChange()
            }
        }
    }
}
