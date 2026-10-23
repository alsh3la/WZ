//
//  ClipboardStore.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  ClipboardStore.swift
//  Grim
//
//  Single source of truth for the Cloud Clipboard screen.
//  • @Published state + Combine pipeline for the filtered/sorted list.
//  • Offline cache: the last successful fetch is written to disk and loaded on launch,
//    so the list is there instantly and still there when the network fails.
//  • No polling (the website polls every 2 s; on a phone that drains battery).
//    Fetches happen on screen appear, on returning to the foreground, and on pull-to-refresh
//    (the view controller triggers them — see ClipboardViewController).

import Foundation
import Combine

@MainActor
final class ClipboardStore: ObservableObject {

    static let shared = ClipboardStore()

    enum Status: Equatable {
        case idle
        case syncing
        case synced
        case offline        // last fetch failed; showing the cached copy
        case signedOut      // no valid token (never signed in, expired, or sign-in dismissed)
    }

    struct LoginPrompt {
        let message:  String?     // nil on first sign-in
        let lastUser: String      // prefill; the password is never stored
    }

    // MARK: Published state

    @Published private(set) var entries: [ClipEntry]  = []
    @Published private(set) var folders: [ClipFolder] = []
    /// `entries` after folder filter + search, pinned first then newest.
    @Published private(set) var visibleEntries: [ClipEntry] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var status: Status = .idle
    @Published private(set) var loginPrompt: LoginPrompt?

    @Published var searchText = ""
    /// nil = all notes (like the website's "Clipboard"), "" = MAIN (no folder), otherwise a folder id.
    @Published var selectedFolderID: String?

    // MARK: Internals

    let client = ClipboardAPIClient()
    private var authContinuation: CheckedContinuation<Bool, Never>?
    private var lastAttempt: Date?
    private var pendingWrites = 0
    private var writeGeneration = 0
    private var needsCatchUpRefresh = false
    private static let userKey = "RSCod.clipboardUser"
    private static let minRefreshInterval: TimeInterval = 5

    private init() {
        if let cached = ClipboardCache.load() {
            entries  = cached.entries
            folders  = cached.folders
            lastSync = cached.savedAt
        }

        // First emission is immediate (prepend); later keystrokes are debounced.
        let search = $searchText
            .dropFirst()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .prepend("")
            .removeDuplicates()

        Publishers.CombineLatest3($entries, $folders, $selectedFolderID)
            .combineLatest(search)
            .map { triple, query in
                Self.filter(entries: triple.0, folders: triple.1, folder: triple.2, query: query)
            }
            .assign(to: &$visibleEntries)
    }

    // MARK: Refresh

    /// Fetches entries + folders. `force` skips the 5 s throttle (pull-to-refresh, menu).
    func refresh(force: Bool = false) async {
        guard status != .syncing else { return }
        if !force, let t = lastAttempt, Date().timeIntervalSince(t) < Self.minRefreshInterval { return }
        lastAttempt = Date()
        status = .syncing

        await installAuthHandler()
        let generation = writeGeneration

        do {
            let snapshot = try await client.fetchSnapshot()
            if generation != writeGeneration || pendingWrites > 0 {
                // A write started or finished while we were fetching: this snapshot may not
                // include it. Drop it and fetch again once the writes have settled.
                status = .idle
                if pendingWrites == 0 { Task { [self] in await refresh(force: true) } }
                else { needsCatchUpRefresh = true }
                return
            }
            apply(snapshot)
            status = .synced
            ClipboardCache.save(snapshot)
        } catch ClipboardAPIError.cancelled, ClipboardAPIError.unauthorized {
            status = .signedOut
        } catch is CancellationError {
            status = .idle
        } catch {
            status = .offline
        }
    }

    private func installAuthHandler() async {
        await client.setAuthHandler { [weak self] message in
            guard let self else { return false }
            return await self.requestLogin(message: message)
        }
    }

    private func apply(_ s: ClipboardSnapshot) {
        if s.entries != entries { entries = s.entries }
        if s.folders != folders { folders = s.folders }
        lastSync = s.savedAt
        // The selected folder may have been deleted on the website.
        if let sel = selectedFolderID, !sel.isEmpty, !s.folders.contains(where: { $0.id == sel }) {
            selectedFolderID = nil
        }
    }

    // MARK: Auth

    /// Called by the login sheet. Throws `.invalidCredentials` / `.network` for the sheet to display.
    func login(user: String, pass: String) async throws {
        try await client.login(user: user, pass: pass)
        UserDefaults.standard.set(user, forKey: Self.userKey)   // username only
    }

    func signOut() {
        client.signOut()
        ClipboardCache.clear()
        entries = []
        folders = []
        lastSync = nil
        selectedFolderID = nil
        status = .signedOut
    }

    /// Suspends the client's request until the user signs in (true) or dismisses the sheet (false).
    private func requestLogin(message: String?) async -> Bool {
        if let old = authContinuation {          // defensive: never leave a continuation hanging
            authContinuation = nil
            old.resume(returning: false)
        }
        return await withCheckedContinuation { cont in
            authContinuation = cont
            loginPrompt = LoginPrompt(message: message,
                                      lastUser: UserDefaults.standard.string(forKey: Self.userKey) ?? "")
        }
    }

    /// The login sheet calls this exactly once when it goes away.
    func resolveLogin(success: Bool) {
        loginPrompt = nil
        let cont = authContinuation
        authContinuation = nil
        cont?.resume(returning: success)
    }


    // MARK: Writes

    static func userMessage(for error: Error) -> String {
        guard let e = error as? ClipboardAPIError else { return "Couldn't save the change." }
        switch e {
        case .notFound:               return "That note was deleted elsewhere."
        case .rejected(let message):  return message
        case .cancelled, .unauthorized: return "Sign in to save changes."
        case .network:                return "Couldn't reach the server. Nothing was changed."
        default:                      return "Couldn't save the change."
        }
    }

    /// Adds a note. Throws on failure (list unchanged). Returns the server's copy.
    @discardableResult
    func createNote(title: String, text: String, folderId: String, pinned: Bool) async throws -> ClipEntry {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let x = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !x.isEmpty else { throw ClipboardAPIError.rejected("Add a title or some text.") }

        let draft = ClipDraft(id: newID(), title: t, text: x, folderId: folderId, pinned: pinned)
        do {
            let saved = try await performWrite { try await client.createNote(draft) }
            replace(saved)
            persist()
            return saved
        } catch {
            noteFailure(error)
            throw error
        }
    }

    /// Edits title / text / folder / pin of one note. Throws on failure (list unchanged).
    func updateNote(id: String, title: String, text: String, folderId: String, pinned: Bool) async throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let x = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !x.isEmpty else { throw ClipboardAPIError.rejected("Add a title or some text.") }

        do {
            let saved = try await performWrite {
                try await client.updateNote(id: id, patch: ClipPatch(title: t, text: x, folderId: folderId, pinned: pinned))
            }
            replace(saved)
            persist()
        } catch {
            dropIfMissing(error, id: id)
            noteFailure(error)
            throw error
        }
    }

    func setPinned(id: String, pinned: Bool) async throws {
        try await patchOptimistically(id: id, patch: ClipPatch(pinned: pinned)) { $0.pinned = pinned }
    }

    func moveNote(id: String, toFolder folderId: String) async throws {
        try await patchOptimistically(id: id, patch: ClipPatch(folderId: folderId)) { $0.folderId = folderId }
    }

    func deleteNote(id: String) async throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let removed = entries.remove(at: index)
        do {
            try await performWrite { try await client.deleteNote(id: id) }
            persist()
        } catch {
            if !entries.contains(where: { $0.id == id }) {
                entries.insert(removed, at: min(index, entries.count))
            }
            noteFailure(error)
            throw error
        }
    }

    // MARK: Bulk writes (multi-select)

    /// Each returns how many notes FAILED (0 = all good). Every note still goes through the
    /// single-note endpoints with the same optimistic update + rollback rules.
    func setPinned(ids: [String], pinned: Bool) async -> Int {
        await runBatch(ids) { [self] id in try await setPinned(id: id, pinned: pinned) }
    }

    func moveNotes(ids: [String], toFolder folderId: String) async -> Int {
        await runBatch(ids) { [self] id in try await moveNote(id: id, toFolder: folderId) }
    }

    func deleteNotes(ids: [String]) async -> Int {
        await runBatch(ids) { [self] id in try await deleteNote(id: id) }
    }

    private func runBatch(_ ids: [String],
                          _ op: @escaping @MainActor @Sendable (String) async throws -> Void) async -> Int {
        await withTaskGroup(of: Bool.self) { group in
            for id in ids {
                group.addTask { @MainActor in
                    do { try await op(id); return true } catch { return false }
                }
            }
            var failed = 0
            for await ok in group where !ok { failed += 1 }
            return failed
        }
    }

    // MARK: Write helpers

    private func patchOptimistically(id: String, patch: ClipPatch,
                                     apply change: (inout ClipEntry) -> Void) async throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let original = entries[index]
        change(&entries[index])
        do {
            let saved = try await performWrite { try await client.updateNote(id: id, patch: patch) }
            replace(saved)
            persist()
        } catch {
            if dropIfMissing(error, id: id) == false { replace(original) }   // roll back
            noteFailure(error)
            throw error
        }
    }

    /// Counts the write as in flight so refreshes don't apply a stale snapshot over it.
    private func performWrite<T>(_ operation: () async throws -> T) async throws -> T {
        pendingWrites += 1
        writeGeneration += 1
        defer {
            pendingWrites -= 1
            writeGeneration += 1
            if pendingWrites == 0, needsCatchUpRefresh {
                needsCatchUpRefresh = false
                Task { [self] in await refresh(force: true) }
            }
        }
        await installAuthHandler()
        return try await operation()
    }

    private func replace(_ entry: ClipEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry }
        else { entries.insert(entry, at: 0) }
    }

    /// The note was deleted elsewhere: forget it locally. Returns true if it did.
    @discardableResult
    private func dropIfMissing(_ error: Error, id: String) -> Bool {
        guard case ClipboardAPIError.notFound = error else { return false }
        entries.removeAll { $0.id == id }
        persist()
        return true
    }

    /// After a refused change (deleted note, vanished folder) re-sync so the screen shows the truth.
    private func noteFailure(_ error: Error) {
        guard let e = error as? ClipboardAPIError else { return }
        switch e {
        case .notFound, .rejected:
            if pendingWrites == 0 { Task { [self] in await refresh(force: true) } }
            else { needsCatchUpRefresh = true }
        default: break
        }
    }

    private func persist() {
        ClipboardCache.save(ClipboardSnapshot(entries: entries, folders: folders,
                                              savedAt: lastSync ?? Date()))
    }

    /// Millisecond ids, like the website (Date.now().toString()), made unique locally.
    private func newID() -> String {
        var n = Int64(Date().timeIntervalSince1970 * 1000)
        while entries.contains(where: { $0.id == String(n) }) { n += 1 }
        return String(n)
    }

    // MARK: Filtering

    private static func filter(entries: [ClipEntry], folders: [ClipFolder],
                               folder: String?, query: String) -> [ClipEntry] {
        let known = Set(folders.map { $0.id })
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)

        return entries
            .filter { e in
                switch folder {
                case nil:
                    break
                case let id? where id.isEmpty:       // MAIN: no folder, or a folder that no longer exists
                    if !e.folderId.isEmpty && known.contains(e.folderId) { return false }
                case let id?:
                    if e.folderId != id { return false }
                }
                guard !q.isEmpty else { return true }
                return e.title.localizedCaseInsensitiveContains(q)
                    || e.text.localizedCaseInsensitiveContains(q)
            }
            .sorted { a, b in a.pinned != b.pinned ? a.pinned : a.ts > b.ts }
    }
}

// MARK: - Offline cache

/// Last successful response, kept in Application Support. Loaded on launch, rewritten after
/// every successful fetch, deleted on sign-out.
enum ClipboardCache {

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("clipboard_snapshot.json")
    }

    static func load() -> ClipboardSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(ClipboardSnapshot.self, from: data)
    }

    static func save(_ snapshot: ClipboardSnapshot) {
        let url = fileURL
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            // Notes can contain secrets: readable only after the first unlock.
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
