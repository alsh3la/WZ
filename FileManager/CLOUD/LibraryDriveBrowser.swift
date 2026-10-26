//
//  LibraryDriveBrowser.swift
//  Google Drive merged into the Library.
//
//  • Root: the Library root switches between Device and Cloud (see LibraryInfinityGauge).
//    Cloud mode reuses the Library header, rows, grid, sort and filters.
//  • Folders: every Drive folder is *pushed* on the Library NavigationPath (DriveRoute),
//    so swipe-back, the long-press back history and a tappable breadcrumb all work.
//  • Folder listings are cached (instant back) and refreshed in the background.
//

import SwiftUI
import ImageIO
import UniformTypeIdentifiers

// MARK: - Navigation model

struct DriveCrumb: Hashable {
    let id: String
    let name: String
}

/// One pushed Drive folder. `trail` is how you got here (never empty).
struct DriveRoute: Hashable {
    let trail: [DriveCrumb]
    var id: String { trail.last?.id ?? "root" }
    var name: String { trail.last?.name ?? "Google Drive" }
}

// MARK: - DriveItem helpers

private enum DriveDate {
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) static let plain = ISO8601DateFormatter()
    static func parse(_ s: String) -> Date? { fractional.date(from: s) ?? plain.date(from: s) }
}

extension DriveItem {
    var libraryKind: LibraryKind {
        if isFolder { return .folder }
        if mimeType.hasPrefix("video/") { return .video }
        if mimeType.hasPrefix("audio/") { return .audio }
        if mimeType.hasPrefix("image/") { return .image }
        if mimeType == "application/zip" { return .archive }
        if mimeType.hasPrefix("text/") { return .text }
        return .other
    }

    /// Folders reuse LibraryEntry's per-name colour palette so they look like local folders.
    private var folderProxy: LibraryEntry {
        LibraryEntry(url: URL(fileURLWithPath: "/" + name), isDirectory: true, size: 0, modified: nil)
    }

    var tint: Color { isFolder ? folderProxy.tint : libraryKind.tint }
    var tileFill: Color { isFolder ? folderProxy.tileFill : libraryKind.tileFill }
    var symbol: String { isGoogleDoc ? "doc.richtext" : (isFolder ? folderProxy.icon : libraryKind.icon) }

    /// Same soft diagonal wash as local Library tiles.
    var tileGradient: LinearGradient {
        if isFolder { return folderProxy.tileGradient }
        let base = libraryKind == .other ? LibraryTheme.accent : libraryKind.tint
        return LinearGradient(colors: [base.opacity(0.32), base.opacity(0.10)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Image / video with a Drive-generated preview -> big square thumbnail in grid mode.
    var hasPreview: Bool { libraryKind == .image || (libraryKind == .video && thumbnailLink != nil) }

    var byteSize: Int64 { Int64(size ?? "") ?? 0 }
    var modifiedDate: Date? { modifiedTime.flatMap(DriveDate.parse) }

    var subtitle: String {
        var parts: [String] = []
        if isFolder {
            parts.append("Folder")
        } else if let n = Int64(size ?? "") {
            parts.append(ByteCountFormatter.string(fromByteCount: n, countStyle: .file))
        } else if isGoogleDoc {
            parts.append(export != nil ? "Google file · .\(export!.ext)" : "Not downloadable")
        }
        if let d = modifiedDate { parts.append(d.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }
}

extension LibraryFilter {
    func matches(_ item: DriveItem) -> Bool {
        let k = item.libraryKind
        switch self {
        case .all:     return true
        case .folders: return k == .folder
        case .video:   return k == .video
        case .audio:   return k == .audio
        case .images:  return k == .image
        case .other:   return ![.folder, .video, .audio, .image].contains(k)
        }
    }
}

// MARK: - API additions (quota, search, rename, trash)

extension GoogleDriveAPI {
    struct Quota {
        let used: Int64
        let limit: Int64?       // nil = unlimited
    }

    static func quota() async throws -> Quota {
        struct About: Decodable {
            struct Q: Decodable { let limit: String?; let usage: String? }
            let storageQuota: Q
        }
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/about")!
        c.queryItems = [.init(name: "fields", value: "storageQuota(limit,usage)")]
        let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(resp, data: data)
        let q = try JSONDecoder().decode(About.self, from: data).storageQuota
        return Quota(used: Int64(q.usage ?? "") ?? 0, limit: q.limit.flatMap { Int64($0) })
    }

    /// Whole-Drive name search.
    static func search(_ text: String) async throws -> [DriveItem] {
        struct Page: Decodable { let files: [DriveItem] }
        let esc = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        c.queryItems = [
            .init(name: "q", value: "name contains '\(esc)' and trashed = false"),
            .init(name: "fields", value: "files(id,name,mimeType,size,modifiedTime,thumbnailLink)"),
            .init(name: "orderBy", value: "folder,name"),
            .init(name: "pageSize", value: "80"),
            .init(name: "supportsAllDrives", value: "true"),
            .init(name: "includeItemsFromAllDrives", value: "true")
        ]
        let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(resp, data: data)
        return try JSONDecoder().decode(Page.self, from: data).files
    }

    private static func patch(_ id: String, _ body: [String: Any]) async throws {
        var r = try await request(URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?supportsAllDrives=true")!)
        r.httpMethod = "PATCH"
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: r)
        try check(resp, data: data)
    }

    static func rename(_ id: String, to name: String) async throws { try await patch(id, ["name": name]) }

    /// Moves to Drive's own trash (recoverable from Drive for 30 days).
    static func trash(_ id: String) async throws { try await patch(id, ["trashed": true]) }

    /// Sub-folders of `parent` only (used by the Move picker).
    static func listFolders(parent: String) async throws -> [DriveItem] {
        struct Page: Decodable { let files: [DriveItem]; let nextPageToken: String? }
        var all: [DriveItem] = []
        var token: String?
        repeat {
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var q: [URLQueryItem] = [
                .init(name: "q", value: "'\(parent)' in parents and trashed = false and mimeType = 'application/vnd.google-apps.folder'"),
                .init(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,thumbnailLink)"),
                .init(name: "orderBy", value: "name"),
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

    /// Moves a file or folder into Drive folder `dest` ("root" = My Drive).
    static func move(_ id: String, to dest: String) async throws {
        struct Parents: Decodable { let parents: [String]? }
        struct Ident: Decodable { let id: String }
        let files = "https://www.googleapis.com/drive/v3/files/"

        // current parents
        var c = URLComponents(string: files + id)!
        c.queryItems = [.init(name: "fields", value: "parents"), .init(name: "supportsAllDrives", value: "true")]
        let (pd, pr) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(pr, data: pd)
        let old = try JSONDecoder().decode(Parents.self, from: pd).parents ?? []

        // resolve the "root" alias to the real folder id
        var target = dest
        if dest == "root" {
            var rc = URLComponents(string: files + "root")!
            rc.queryItems = [.init(name: "fields", value: "id")]
            let (rd, rr) = try await URLSession.shared.data(for: try await request(rc.url!))
            try check(rr, data: rd)
            target = try JSONDecoder().decode(Ident.self, from: rd).id
        }
        guard target != id else { throw GoogleAuthError.server("Can't move a folder into itself.") }
        guard !old.contains(target) else { throw GoogleAuthError.server("Already in that folder.") }

        var m = URLComponents(string: files + id)!
        var q: [URLQueryItem] = [
            .init(name: "addParents", value: target),
            .init(name: "supportsAllDrives", value: "true"),
            .init(name: "fields", value: "id")
        ]
        if !old.isEmpty { q.append(.init(name: "removeParents", value: old.joined(separator: ","))) }
        m.queryItems = q
        var r = try await request(m.url!)
        r.httpMethod = "PATCH"
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("{}".utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        try check(resp, data: data)
    }
}

// MARK: - Folder model + store

@MainActor
final class DriveFolderModel: ObservableObject {
    let id: String
    @Published private(set) var items: [DriveItem] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var error: String?

    init(id: String) { self.id = id }

    /// Stale-while-revalidate: cached items stay on screen while the refresh runs.
    func load(force: Bool = false) async {
        guard GoogleAuth.shared.isSignedIn else { return }
        if loading && !force { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let list = try await GoogleDriveAPI.list(parent: id)
            if loaded { withAnimation(.smooth(duration: 0.35)) { items = list } } else { items = list }
            loaded = true
        } catch {
            if !DriveStore.isCancel(error) { self.error = error.localizedDescription }
        }
    }

    func clear() { items = []; loaded = false; error = nil; loading = false }

    func remove(_ id: String) {
        withAnimation(.smooth(duration: 0.3)) { items.removeAll { $0.id == id } }
    }

    /// Filter + sort the same way the local file view does (folders always first).
    static func arrange(_ list: [DriveItem], filter: LibraryFilter, sort: LibrarySort, reversed: Bool) -> [DriveItem] {
        let ordered = list.filter { filter.matches($0) }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch sort {
            case .name:
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .date:
                return (a.modifiedTime ?? "") > (b.modifiedTime ?? "")      // RFC 3339 sorts lexicographically
            case .size:
                return a.byteSize > b.byteSize
            case .kind:
                if a.libraryKind.rank != b.libraryKind.rank { return a.libraryKind.rank < b.libraryKind.rank }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
        guard reversed else { return ordered }
        return Array(ordered.filter(\.isFolder).reversed()) + Array(ordered.filter { !$0.isFolder }.reversed())
    }
}

@MainActor
final class DriveStore: ObservableObject {
    static let shared = DriveStore()

    private var models: [String: DriveFolderModel] = [:]
    private var searchGen = 0

    @Published private(set) var quota: GoogleDriveAPI.Quota?
    @Published private(set) var hits: [DriveItem] = []
    @Published private(set) var searching = false

    nonisolated static func isCancel(_ e: Error) -> Bool {
        e is CancellationError || (e as? URLError)?.code == .cancelled
    }

    func model(for id: String) -> DriveFolderModel {
        if let m = models[id] { return m }
        let m = DriveFolderModel(id: id)
        models[id] = m
        return m
    }

    /// Called on sign-out: keeps model objects alive (views hold them) but empties them.
    func reset() {
        models.values.forEach { $0.clear() }
        quota = nil
        hits = []
        searching = false
    }

    func refreshQuota() async {
        guard GoogleAuth.shared.isSignedIn else { return }
        if let q = try? await GoogleDriveAPI.quota() { quota = q }
    }

    // Storage gauge numbers

    var quotaFraction: Double? {
        guard let q = quota else { return nil }
        guard let l = q.limit, l > 0 else { return 0.12 }
        return Double(q.used) / Double(l)
    }

    var quotaDetail: String {
        guard let q = quota else { return GoogleAuth.shared.isSignedIn ? "Browse" : "Sign in" }
        return "\(ByteCountFormatter.string(fromByteCount: q.used, countStyle: .file)) used"
    }

    // Search

    func runSearch(_ raw: String) async {
        searchGen += 1
        let gen = searchGen
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, GoogleAuth.shared.isSignedIn else { hits = []; searching = false; return }
        try? await Task.sleep(for: .milliseconds(320))
        if Task.isCancelled || gen != searchGen { return }
        searching = true
        do {
            let found = try await GoogleDriveAPI.search(q)
            guard gen == searchGen else { return }
            withAnimation(.smooth(duration: 0.3)) { hits = found }
            searching = false
        } catch {
            guard gen == searchGen else { return }
            searching = false
            if !Self.isCancel(error) { hits = [] }
        }
    }

    func clearHits() { searchGen += 1; hits = []; searching = false }
    func dropHit(_ id: String) { hits.removeAll { $0.id == id } }
    func renameHit(_ id: String, to name: String) {
        hits = hits.map { $0.id == id
            ? DriveItem(id: $0.id, name: name, mimeType: $0.mimeType, size: $0.size, modifiedTime: $0.modifiedTime,
                        thumbnailLink: $0.thumbnailLink)
            : $0 }
    }

    // Header text

    func summary(for model: DriveFolderModel, query: String, includeQuota: Bool) -> String {
        guard GoogleAuth.shared.isSignedIn else { return "Not connected" }
        if !query.isEmpty {
            if searching && hits.isEmpty { return "Searching Drive…" }
            let n = hits.count
            return "\(n) result\(n == 1 ? "" : "s") in Drive"
        }
        guard model.loaded else { return model.error == nil ? "Loading…" : "Couldn’t load" }
        let f = model.items.filter(\.isFolder).count
        let d = model.items.count - f
        var s = "\(f) folder\(f == 1 ? "" : "s"), \(d) file\(d == 1 ? "" : "s")"
        if includeQuota, let q = quota {
            s += " · \(ByteCountFormatter.string(fromByteCount: q.used, countStyle: .file)) used"
        }
        return s
    }

    func visibleCount(model: DriveFolderModel, query: String, filter: LibraryFilter) -> Int {
        (query.isEmpty ? model.items : hits).filter { filter.matches($0) }.count
    }
}

// MARK: - Per-screen UI state + actions

struct DriveUploadRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

@MainActor
final class DriveUI: ObservableObject {
    let folderID: String

    @Published var showImporter = false
    @Published var showLocalPicker = false
    @Published var showNewFolder = false
    @Published var newFolderName = ""
    @Published var renameTarget: DriveItem?
    @Published var renameText = ""
    @Published var trashTarget: DriveItem?
    @Published var moveTarget: DriveItem?
    @Published var uploadRequest: DriveUploadRequest?
    @Published var busy: String?
    @Published var toast: String?
    @Published var errorText: String?
    @Published var signingIn = false

    private var active = 0
    private var toastTask: Task<Void, Never>?

    init(folderID: String) { self.folderID = folderID }

    private func begin(_ text: String) { active += 1; busy = text }
    private func end() { active = max(0, active - 1); if active == 0 { busy = nil } }

    private func flash(_ text: String) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.45, bounce: 0.3)) { toast = text }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { withAnimation(.smooth) { toast = nil } }
        }
    }

    private func refreshFolder(_ id: String? = nil) async {
        await DriveStore.shared.model(for: id ?? folderID).load(force: true)
        await DriveStore.shared.refreshQuota()
    }

    // Auth

    func signIn() {
        guard !signingIn else { return }
        signingIn = true
        Task {
            defer { signingIn = false }
            do { try await GoogleAuth.shared.signIn() }
            catch GoogleAuthError.cancelled {}
            catch let e as NSError where e.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && e.code == 1 {}
            catch { errorText = error.localizedDescription }
        }
    }

    func signOut() {
        GoogleAuth.shared.signOut()
        DriveStore.shared.reset()
    }

    // Transfers

    /// Files land in the Library root (Documents), exactly where local files live.
    func download(_ item: DriveItem) {
        guard item.downloadable else { return }
        begin("Downloading \(item.name)…")
        Task {
            do {
                try await GoogleDriveAPI.download(item, to: LibraryStore.documents) { [weak self] name in
                    self?.busy = "Downloading \(name)…"
                }
                end()
                flash("Saved “\(item.name)” to Library")
            } catch {
                end()
                errorText = error.localizedDescription
            }
            NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
        }
    }

    func upload(_ urls: [URL], scoped: Bool, parent: String? = nil) {
        guard !urls.isEmpty else { return }
        let parent = parent ?? folderID
        begin("Uploading…")
        Task {
            do {
                for (i, u) in urls.enumerated() {
                    let ok = scoped && u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await GoogleDriveAPI.upload(u, to: parent) { [weak self] name in
                        self?.busy = "Uploading \(name) (\(i + 1)/\(urls.count))…"
                    }
                }
                end()
                flash(urls.count == 1 ? "Uploaded “\(urls[0].lastPathComponent)”" : "Uploaded \(urls.count) items")
            } catch {
                end()
                errorText = error.localizedDescription
            }
            await refreshFolder(parent)
        }
    }

    // Drive-side edits

    func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        begin("Creating folder…")
        Task {
            do {
                _ = try await GoogleDriveAPI.createFolder(name: name, parent: folderID)
                end()
                flash("Created “\(name)”")
            } catch {
                end()
                errorText = error.localizedDescription
            }
            await refreshFolder()
        }
    }

    func beginRename(_ item: DriveItem) { renameTarget = item; renameText = item.name }

    func rename() {
        guard let item = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !name.isEmpty, name != item.name else { return }
        begin("Renaming…")
        Task {
            do {
                try await GoogleDriveAPI.rename(item.id, to: name)
                DriveStore.shared.renameHit(item.id, to: name)
                end()
            } catch {
                end()
                errorText = error.localizedDescription
            }
            await refreshFolder()
        }
    }

    func beginMove(_ item: DriveItem) { moveTarget = item }

    /// Moves `item` into Drive folder `dest` ("root" = My Drive).
    func move(_ item: DriveItem, to dest: String) {
        moveTarget = nil
        begin("Moving…")
        Task {
            do {
                try await GoogleDriveAPI.move(item.id, to: dest)
                DriveStore.shared.model(for: folderID).remove(item.id)
                DriveStore.shared.dropHit(item.id)
                end()
                flash("Moved “\(item.name)”")
            } catch {
                end()
                errorText = error.localizedDescription
            }
            await refreshFolder()
            let target = DriveStore.shared.model(for: dest)
            if dest != folderID, target.loaded { await target.load(force: true) }
        }
    }

    func trashConfirmed() {
        guard let item = trashTarget else { return }
        trashTarget = nil
        begin("Moving to Drive trash…")
        Task {
            do {
                try await GoogleDriveAPI.trash(item.id)
                DriveStore.shared.dropHit(item.id)
                end()
                flash("Moved “\(item.name)” to Drive trash")
            } catch {
                end()
                errorText = error.localizedDescription
            }
            await refreshFolder()
        }
    }
}

// MARK: - Row motion (staggered entrance + directional exit)

struct LibraryRowFX {
    var enabled = false      // run the entrance animation?
    var fromX: CGFloat = 0   // entrance offset
    var out = false          // exit state (rows slide / blur / fade away)
    var outX: CGFloat = 0
}

private struct LibraryRowMotion: ViewModifier {
    let fx: LibraryRowFX
    let index: Int
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(fx: LibraryRowFX, index: Int) {
        self.fx = fx
        self.index = index
        // rows far down the list never animate (cheap, and avoids replays while scrolling)
        _shown = State(initialValue: !fx.enabled || index > 14)
    }

    func body(content: Content) -> some View {
        let settled = shown || reduceMotion
        content
            .opacity(fx.out ? 0 : (settled ? 1 : 0))
            .offset(x: fx.out ? fx.outX : (settled ? 0 : fx.fromX))
            .blur(radius: fx.out ? 5 : (settled ? 0 : 7))
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(duration: 0.55, bounce: 0.2).delay(Double(index) * 0.035)) { shown = true }
            }
    }
}

extension View {
    func libraryRowFX(_ fx: LibraryRowFX, index: Int) -> some View {
        modifier(LibraryRowMotion(fx: fx, index: index))
    }
}

// MARK: - Cells

/// Drive-generated thumbnails (images, videos, PDFs, Google files), cached in memory.
enum DriveThumb {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()

    @MainActor
    static func load(_ item: DriveItem, maxPixel: Int) async -> UIImage? {
        let key = "\(item.id)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let token = try? await GoogleAuth.shared.validToken()

        // 1) Drive's own preview (images, videos, PDFs, Google files)
        var data: Data?
        if let link = item.thumbnailLink {
            // thumbnailLink ends in "=s220"; ask for the size we need
            let sized = link.replacingOccurrences(of: "=s\\d+$", with: "=s\(maxPixel)", options: .regularExpression)
            if let url = URL(string: sized) {
                for useAuth in [true, false] {               // some links want the token, some reject it
                    data = await fetch(url, token: useAuth ? token : nil)
                    if data != nil || Task.isCancelled { break }
                }
            }
        }
        // 2) No preview (yet) -> for normal-sized images, downsample the file itself
        if data == nil, !Task.isCancelled, item.libraryKind == .image,
           item.byteSize > 0, item.byteSize <= 12_000_000,
           let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(item.id)?alt=media&supportsAllDrives=true") {
            data = await fetch(url, token: token)
        }
        guard let data else { return nil }
        let img = await Task.detached(priority: .utility) { downsample(data, maxPixel) }.value
        if let img { cache.setObject(img, forKey: key) }
        return img
    }

    private static func fetch(_ url: URL, token: String?) async -> Data? {
        var req = URLRequest(url: url)
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (d, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    nonisolated private static func downsample(_ data: Data, _ maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct DriveTile: View {
    let item: DriveItem
    var side: CGFloat? = nil          // nil = fills available width, square
    var iconSize: CGFloat = 19
    var corner: CGFloat = 12

    @State private var thumb: UIImage?

    var body: some View {
        Group {
            if let side {
                Color.clear.frame(width: side, height: side)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
        }
        .overlay {
            ZStack {
                Rectangle().fill(item.tileGradient)
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .transition(.opacity.combined(with: .scale(scale: 1.06)))
                    if item.libraryKind == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(7)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundColor(item.tint)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
            .stroke(item.tint.opacity(0.22), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            // tiny cloud badge so Drive items are recognisable next to local ones
            Image(systemName: "icloud.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(LibraryCloudTheme.tint)
                .padding(3)
                .background(thumb == nil ? Color.clear : Color.black.opacity(0.4), in: Circle())
                .padding(2)
        }
        .task(id: item.id) {
            guard !item.isFolder, item.thumbnailLink != nil || item.libraryKind == .image else { thumb = nil; return }
            let img = await DriveThumb.load(item, maxPixel: side == nil ? 480 : 160)
            withAnimation(.easeOut(duration: 0.3)) { thumb = img }
        }
    }
}

struct DriveRow: View {
    let item: DriveItem

    var body: some View {
        HStack(spacing: 14) {
            DriveTile(item: item, side: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(item.downloadable ? .white : LibraryTheme.secondary)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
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
}

struct DriveGridCell: View {
    let item: DriveItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.hasPreview {
                DriveTile(item: item, side: nil, iconSize: 34, corner: 14)
                    .padding(.bottom, 10)
            } else {
                DriveTile(item: item, side: 40, iconSize: 18, corner: 12)
                Spacer(minLength: 16)
            }
            Text(item.name)
                .font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                .lineLimit(2)
            Text(item.subtitle)
                .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                .lineLimit(1).padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .libraryCard()
        .background(alignment: .topLeading) {
            if item.isFolder {
                UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                    .fill(item.tint.opacity(0.28))
                    .frame(width: 56, height: 10)
                    .padding(.leading, 16)
                    .offset(y: -7)
            }
        }
        .contentShape(Rectangle())
    }
}

struct DriveItemMenu: View {
    let item: DriveItem
    @ObservedObject var ui: DriveUI
    let onOpen: (DriveItem) -> Void

    var body: some View {
        if item.isFolder {
            Button { onOpen(item) } label: { Label("Open", systemImage: "folder") }
        }
        if item.downloadable {
            Button { ui.download(item) } label: {
                Label(item.isFolder ? "Download Folder" : "Download", systemImage: "arrow.down.circle")
            }
        }
        Button { UIPasteboard.general.string = item.name } label: { Label("Copy Name", systemImage: "doc.on.clipboard") }
        Button { ui.beginRename(item) } label: { Label("Rename", systemImage: "pencil") }
        Button { ui.beginMove(item) } label: { Label("Move to…", systemImage: "arrow.turn.down.right") }
        Button(role: .destructive) { ui.trashTarget = item } label: { Label("Move to Trash", systemImage: "trash") }
    }
}

// MARK: - Move picker

struct DriveMoveSheet: View {
    var eyebrow: String
    var actionTitle = "Move Here"
    var excluding: String? = nil
    let onMove: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var trail: [DriveCrumb] = []
    @State private var folders: [DriveItem] = []
    @State private var loading = true
    @State private var errorText: String?

    private var currentID: String { trail.last?.id ?? "root" }
    private var title: String { trail.last?.name ?? "My Drive" }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: eyebrow, title: title)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                if loading && folders.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else if let errorText {
                    Text(errorText)
                        .foregroundColor(LibraryTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else if folders.isEmpty {
                    Text("No subfolders")
                        .foregroundColor(LibraryTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }

                ForEach(folders) { f in
                    Button { trail.append(DriveCrumb(id: f.id, name: f.name)) } label: {
                        HStack(spacing: 14) {
                            DriveTile(item: f, side: 42, iconSize: 18, corner: 11)
                            Text(f.name)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                    if trail.isEmpty {
                        Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                    } else {
                        Button { trail.removeLast() } label: {
                            Label("Back", systemImage: "chevron.left").foregroundColor(LibraryTheme.accent)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(actionTitle) {
                        let dest = currentID
                        dismiss()
                        onMove(dest)
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(LibraryTheme.accent)
                }
            }
            .task(id: currentID) { await load() }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func load() async {
        folders = []
        errorText = nil
        loading = true
        defer { loading = false }
        do {
            let list = try await GoogleDriveAPI.listFolders(parent: currentID)
            folders = list.filter { $0.id != excluding }    // can't move a folder into itself
        } catch {
            if !DriveStore.isCancel(error) { errorText = error.localizedDescription }
        }
    }
}

// MARK: - Browse state (shared by list and grid)

enum DriveBrowseState {
    case signedOut, loading, searching
    case error(String)
    case empty(String)
    case items([DriveItem])

    @MainActor
    static func make(model: DriveFolderModel, store: DriveStore, signedIn: Bool,
                     query: String, filter: LibraryFilter, sort: LibrarySort, reversed: Bool) -> DriveBrowseState {
        guard signedIn else { return .signedOut }
        if !query.isEmpty {
            let list = DriveFolderModel.arrange(store.hits, filter: filter, sort: sort, reversed: reversed)
            if list.isEmpty { return store.searching ? .searching : .empty("No matches in Drive") }
            return .items(list)
        }
        guard model.loaded else {
            if let e = model.error { return .error(e) }
            return .loading
        }
        let list = DriveFolderModel.arrange(model.items, filter: filter, sort: sort, reversed: reversed)
        if list.isEmpty { return .empty(model.items.isEmpty ? "Empty folder" : "No matches") }
        return .items(list)
    }
}

struct DriveSignInCard: View {
    @ObservedObject var ui: DriveUI

    var body: some View {
        VStack(spacing: 16) {
            LibraryIconTile(symbol: "externaldrive.fill.badge.icloud", side: 64)
            Text("Connect Google Drive").font(.title3.bold()).foregroundColor(.white)
            Text("Browse, download and upload files right next to your Library.")
                .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                .multilineTextAlignment(.center)
            Button { ui.signIn() } label: {
                HStack {
                    if ui.signingIn { ProgressView().tint(.white) }
                    Text("Sign in with Google").fontWeight(.semibold)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(LibraryTheme.accent))
            }
            .buttonStyle(.plain)
            .disabled(ui.signingIn)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .libraryCard()
    }
}

struct DriveSkeleton: View {
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<6, id: \.self) { i in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.08)).frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().fill(Color.white.opacity(0.10))
                            .frame(width: CGFloat(110 + (i * 37) % 90), height: 12)
                        Capsule().fill(Color.white.opacity(0.06)).frame(width: 70, height: 9)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .libraryCard(corner: 18)
                .opacity(pulse ? 0.45 : 1)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(Double(i) * 0.08), value: pulse)
            }
        }
        .onAppear { pulse = true }
    }
}

struct DriveStateBlock: View {
    let state: DriveBrowseState
    @ObservedObject var ui: DriveUI
    var onRetry: () -> Void

    var body: some View {
        switch state {
        case .signedOut:
            DriveSignInCard(ui: ui)
        case .loading:
            DriveSkeleton()
        case .searching:
            HStack(spacing: 10) {
                ProgressView()
                Text("Searching Google Drive…").font(.subheadline).foregroundColor(LibraryTheme.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 18)
        case .error(let message):
            card(symbol: "exclamationmark.icloud", title: "Couldn’t load Drive", detail: message, retry: true)
        case .empty(let message):
            card(symbol: message.hasPrefix("No matches") ? "magnifyingglass" : "folder", title: message, detail: nil, retry: false)
        case .items:
            EmptyView()
        }
    }

    private func card(symbol: String, title: String, detail: String?, retry: Bool) -> some View {
        VStack(spacing: 10) {
            LibraryIconTile(symbol: symbol, side: 56)
            Text(title).font(.headline).foregroundColor(.white)
            if let detail {
                Text(detail).font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
            }
            if retry {
                Button(action: onRetry) {
                    Text("Try Again").fontWeight(.semibold).foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .background(Capsule().fill(LibraryTheme.accent))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

// MARK: - List rows / grid (embedded in the Library root and in pushed Drive folders)

/// Rows for a Drive folder. Drop inside a `List` next to the Library header.
struct LibraryDriveRows: View {
    @ObservedObject var model: DriveFolderModel
    @ObservedObject var ui: DriveUI
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var store = DriveStore.shared

    let query: String
    let filter: LibraryFilter
    let sort: LibrarySort
    let reversed: Bool
    let fx: LibraryRowFX
    let onOpen: (DriveItem) -> Void

    var body: some View {
        let state = DriveBrowseState.make(model: model, store: store, signedIn: auth.isSignedIn,
                                          query: query, filter: filter, sort: sort, reversed: reversed)
        switch state {
        case .items(let list):
            ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                Button { onOpen(item) } label: { DriveRow(item: item) }
                    .buttonStyle(.plain)
                    .libraryRowFX(fx, index: i)
                    .listRowBackground(LibraryRowBackground().libraryRowFX(fx, index: i))
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { ui.trashTarget = item } label: {
                            Label("Trash", systemImage: "trash")
                        }.tint(LibraryTheme.danger)
                        Button { ui.beginRename(item) } label: {
                            Label("Rename", systemImage: "pencil")
                        }.tint(LibraryTheme.accent)
                    }
                    .swipeActions(edge: .leading) {
                        Button { ui.beginMove(item) } label: {
                            Label("Move", systemImage: "arrow.turn.down.right")
                        }.tint(LibraryTheme.accent)
                        if item.downloadable {
                            Button { ui.download(item) } label: {
                                Label(item.isFolder ? "Download Folder" : "Download", systemImage: "arrow.down.circle")
                            }.tint(LibraryCloudTheme.tint)
                        }
                    }
                    .contextMenu { DriveItemMenu(item: item, ui: ui, onOpen: onOpen) }
            }
        default:
            DriveStateBlock(state: state, ui: ui) { Task { await model.load(force: true) } }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
        }
    }
}

struct LibraryDriveGrid: View {
    @ObservedObject var model: DriveFolderModel
    @ObservedObject var ui: DriveUI
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var store = DriveStore.shared

    let query: String
    let filter: LibraryFilter
    let sort: LibrarySort
    let reversed: Bool
    let fx: LibraryRowFX
    let onOpen: (DriveItem) -> Void

    var body: some View {
        let state = DriveBrowseState.make(model: model, store: store, signedIn: auth.isSignedIn,
                                          query: query, filter: filter, sort: sort, reversed: reversed)
        switch state {
        case .items(let list):
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 18) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                    Button { onOpen(item) } label: { DriveGridCell(item: item) }
                        .buttonStyle(.plain)
                        .contextMenu { DriveItemMenu(item: item, ui: ui, onOpen: onOpen) }
                        .libraryRowFX(fx, index: i)
                }
            }
        default:
            DriveStateBlock(state: state, ui: ui) { Task { await model.load(force: true) } }
        }
    }
}

// MARK: - Breadcrumb, search field, filter chips

/// "☁ / Drive / Projects / 2024" — every crumb is tappable and pops straight back to that level.
struct DriveBreadcrumb: View {
    let trail: [DriveCrumb]
    let count: Int
    var onPop: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(LibraryCloudTheme.tint).frame(width: 8, height: 8)
                .shadow(color: LibraryCloudTheme.tint, radius: 5)
                .padding(.leading, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
                            .padding(.trailing, 4)
                        crumb("Drive", depth: 0)
                        ForEach(Array(trail.enumerated()), id: \.offset) { i, c in
                            Text("/").font(.system(size: 13, design: .monospaced)).foregroundColor(LibraryTheme.secondary)
                            crumb(c.name, depth: i + 1)
                        }
                        Color.clear.frame(width: 1, height: 1).id("end")
                    }
                }
                .onAppear { proxy.scrollTo("end", anchor: .trailing) }
            }
            Text("\(count) item\(count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(LibraryTheme.secondary)
                .fixedSize()
                .padding(.trailing, 4)
        }
        .frame(height: 38)
    }

    private func crumb(_ name: String, depth: Int) -> some View {
        let current = depth == trail.count
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onPop?(trail.count - depth)
        } label: {
            Text(name)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(current ? LibraryCloudTheme.tint : LibraryTheme.secondary)
                .padding(.horizontal, 6).frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current || onPop == nil)
        .accessibilityLabel(current ? "Current folder \(name)" : "Go to \(name)")
    }
}

struct DriveSearchField: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(LibraryTheme.secondary)
            TextField("", text: $query, prompt: Text("Search Google Drive").foregroundColor(LibraryTheme.secondary))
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
    }
}

struct LibraryFilterChips: View {
    @Binding var filter: LibraryFilter

    var body: some View {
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

// MARK: - Toolbar menu

struct DriveToolbarMenu: View {
    @ObservedObject var ui: DriveUI
    @Binding var mode: LibraryViewMode
    @Binding var sort: LibrarySort
    @Binding var reversed: Bool
    @ObservedObject private var auth = GoogleAuth.shared

    var body: some View {
        Menu {
            if auth.isSignedIn {
                Section("Upload here") {
                    Button { ui.showLocalPicker = true } label: { Label("From Library", systemImage: "square.grid.2x2") }
                    Button { ui.showImporter = true } label: { Label("From Files", systemImage: "folder") }
                }
                Button { ui.newFolderName = ""; ui.showNewFolder = true } label: {
                    Label("New Drive Folder", systemImage: "folder.badge.plus")
                }
                Divider()
            }
            Picker("View", selection: $mode) {
                ForEach(LibraryViewMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            Picker("Sort By", selection: $sort) {
                ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
            }
            Toggle(isOn: $reversed) { Label("Reverse Order", systemImage: "arrow.up.arrow.down") }
            Divider()
            if auth.isSignedIn {
                if let mail = auth.email { Text(mail) }
                Button(role: .destructive) { ui.signOut() } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else {
                Button { ui.signIn() } label: { Label("Sign in with Google", systemImage: "person.crop.circle.badge.plus") }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(LibraryTheme.bar))
                .overlay(Circle().stroke(LibraryCloudTheme.tint.opacity(0.5), lineWidth: 1))
        }
    }
}

// MARK: - Sheets, alerts, status pill (one modifier so the Library body stays short)

private struct DriveSheets: ViewModifier {
    @ObservedObject var ui: DriveUI

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $ui.showImporter,
                          allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                ui.upload(urls, scoped: true)
            }
            .sheet(isPresented: $ui.showLocalPicker) {
                DriveLocalPicker { urls in ui.upload(urls, scoped: false) }
            }
            .sheet(item: $ui.moveTarget) { item in
                DriveMoveSheet(eyebrow: "Move “\(item.name)”", excluding: item.id) { dest in ui.move(item, to: dest) }
            }
            .sheet(item: $ui.uploadRequest) { req in
                DriveMoveSheet(eyebrow: "Upload to Drive", actionTitle: "Upload Here") { dest in
                    ui.upload(req.urls, scoped: false, parent: dest)
                }
            }
            .alert("New Drive Folder", isPresented: $ui.showNewFolder) {
                TextField("Name", text: $ui.newFolderName)
                Button("Create") { ui.createFolder() }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename on Drive", isPresented: Binding(get: { ui.renameTarget != nil },
                                                           set: { if !$0 { ui.renameTarget = nil } })) {
                TextField("Name", text: $ui.renameText)
                Button("Rename") { ui.rename() }
                Button("Cancel", role: .cancel) { ui.renameTarget = nil }
            }
            .confirmationDialog("Move to Drive trash?",
                                isPresented: Binding(get: { ui.trashTarget != nil },
                                                     set: { if !$0 { ui.trashTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive) { ui.trashConfirmed() }
                Button("Cancel", role: .cancel) {}
            } message: { Text(ui.trashTarget?.name ?? "") }
            .alert("Google Drive", isPresented: Binding(get: { ui.errorText != nil },
                                                        set: { if !$0 { ui.errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(ui.errorText ?? "") }
    }
}

private struct DriveStatusOverlay: ViewModifier {
    @ObservedObject var ui: DriveUI
    let bottomInset: CGFloat

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            Group {
                if let busy = ui.busy {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text(busy).font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Capsule().fill(LibraryTheme.bar))
                    .overlay(Capsule().stroke(LibraryCloudTheme.tint.opacity(0.5), lineWidth: 1))
                    .shadow(color: LibraryCloudTheme.tint.opacity(0.25), radius: 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let toast = ui.toast {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(Color(hex: 0x46D6B4))
                        Text(toast).font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Capsule().fill(LibraryTheme.bar))
                    .overlay(Capsule().stroke(Color(hex: 0x46D6B4).opacity(0.5), lineWidth: 1))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, bottomInset + 18)
            .animation(.spring(duration: 0.45, bounce: 0.25), value: ui.busy)
            .animation(.spring(duration: 0.45, bounce: 0.25), value: ui.toast)
        }
    }
}

/// Thin travelling bar under the nav bar while a cached folder refreshes in the background.
struct DriveRefreshBar: View {
    @State private var go = false

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(LinearGradient(colors: [.clear, LibraryCloudTheme.tint, .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: geo.size.width * 0.35, height: 3)
                .offset(x: go ? geo.size.width : -geo.size.width * 0.35)
        }
        .frame(height: 3)
        .clipped()
        .allowsHitTesting(false)
        .onAppear { withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) { go = true } }
    }
}

private struct DriveLayer: ViewModifier {
    @ObservedObject var ui: DriveUI
    @ObservedObject var model: DriveFolderModel
    let active: Bool
    let bottomInset: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(DriveSheets(ui: ui))
            .modifier(DriveStatusOverlay(ui: ui, bottomInset: bottomInset))
            .overlay(alignment: .top) {
                if active && model.loading && model.loaded { DriveRefreshBar().transition(.opacity) }
            }
    }
}

extension View {
    /// Drive sheets + alerts + transfer pill + background-refresh bar in one call.
    func driveLayer(ui: DriveUI, model: DriveFolderModel, active: Bool, bottomInset: CGFloat) -> some View {
        modifier(DriveLayer(ui: ui, model: model, active: active, bottomInset: bottomInset))
    }
}

// MARK: - Pushed Drive folder screen

struct LibraryDriveFolderView: View {
    let route: DriveRoute
    let bottomInset: CGFloat
    var onOpen: (DriveRoute) -> Void
    var onPop: (Int) -> Void

    @AppStorage("library.viewMode") private var mode: LibraryViewMode = .list
    @AppStorage("library.sort") private var sort: LibrarySort = .name
    @AppStorage("library.reversed") private var reversed = false

    @ObservedObject private var model: DriveFolderModel
    @ObservedObject private var store = DriveStore.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @StateObject private var ui: DriveUI

    @State private var query = ""
    @State private var filter: LibraryFilter = .all

    init(route: DriveRoute, bottomInset: CGFloat,
         onOpen: @escaping (DriveRoute) -> Void, onPop: @escaping (Int) -> Void) {
        self.route = route
        self.bottomInset = bottomInset
        self.onOpen = onOpen
        self.onPop = onPop
        _model = ObservedObject(wrappedValue: DriveStore.shared.model(for: route.id))
        _ui = StateObject(wrappedValue: DriveUI(folderID: route.id))
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var fx: LibraryRowFX { LibraryRowFX(enabled: true, fromX: 28) }

    var body: some View {
        Group {
            if mode == .grid { gridBody } else { listBody }
        }
        .libraryScreenBackground()
        .navigationTitle(route.name)                       // feeds the long-press back history
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }   // big title lives in the header
            ToolbarItem(placement: .topBarTrailing) {
                DriveToolbarMenu(ui: ui, mode: $mode, sort: $sort, reversed: $reversed)
            }
        }
        .task(id: "\(route.id)|\(auth.isSignedIn)") { await model.load() }
        .task(id: query) { await store.runSearch(query) }
        .refreshable {
            await model.load(force: true)
            await store.refreshQuota()
        }
        .onDisappear { store.clearHits() }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .driveLayer(ui: ui, model: model, active: true, bottomInset: bottomInset)
    }

    private func open(_ item: DriveItem) {
        if item.isFolder {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onOpen(DriveRoute(trail: route.trail + [DriveCrumb(id: item.id, name: item.name)]))
        } else if item.downloadable {
            ui.download(item)
        }
    }

    private var listBody: some View {
        List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
            LibraryDriveRows(model: model, ui: ui, query: trimmedQuery, filter: filter,
                             sort: sort, reversed: reversed, fx: fx, onOpen: open)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollIndicators(.hidden)
    }

    private var gridBody: some View {
        ScrollView(showsIndicators: false) {
            header.padding(.horizontal, 20).padding(.top, 4)
            LibraryDriveGrid(model: model, ui: ui, query: trimmedQuery, filter: filter,
                             sort: sort, reversed: reversed, fx: fx, onOpen: open)
                .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(auth.email ?? "Google Drive")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
                Text(route.name)
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(store.summary(for: model, query: trimmedQuery, includeQuota: false))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(LibraryTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            DriveSearchField(query: $query)

            DriveBreadcrumb(trail: route.trail,
                            count: store.visibleCount(model: model, query: trimmedQuery, filter: filter),
                            onPop: onPop)

            LibraryFilterChips(filter: $filter)
        }
    }
}
