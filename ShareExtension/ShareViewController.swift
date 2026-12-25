//
//  ShareViewController.swift
//  Share Extension target ("Open in Grim")
//
//  Receives a link, text, or files from the iOS share sheet.
//    • Link  -> grim://open?url=<link>  (opens immediately, as before)
//    • Text  -> pick: save as .txt/.md into the Library, or send to the mini terminal
//    • Files -> copied into the App Group inbox with progress, then grim://import
//

import UIKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - UI state

@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable { case loading, choose, working, done(String), failed(String) }

    @Published var phase: Phase = .loading
    @Published var text = ""
    @Published var link: URL?
    @Published var fileName = ""
    @Published var asMarkdown = false
    @Published var fileNames: [String] = []
    @Published var currentIndex = 0
    @Published var progress = 0.0

    var onSaveText: () -> Void = {}
    var onSendToTerminal: () -> Void = {}
    var onSaveBookmarks: () -> Void = {}
    /// True when the share is just one link: shows a compact Save Bookmark / Open chooser.
    @Published var linkOnly = false
    var onOpenLink: () -> Void = {}
    var onCancel: () -> Void = {}
}

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Open in Grim").font(.headline)
                Spacer()
                Button(model.phase == .working ? "Cancel" : "Close", action: model.onCancel)
            }
            content
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .choose:
            if model.linkOnly { linkChooser } else { chooser }
        case .working:
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: model.progress)
                if model.fileNames.indices.contains(model.currentIndex) {
                    Text("File \(model.currentIndex + 1) of \(model.fileNames.count): \(model.fileNames[model.currentIndex])")
                        .font(.subheadline).lineLimit(2)
                }
                Text("Keep this screen open until it finishes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        case .done(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private var linkChooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.link?.absoluteString ?? model.text)
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            Button { model.onSaveBookmarks() } label: {
                Label("Save Bookmark", systemImage: "bookmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { model.onOpenLink() } label: {
                Label("Open in Grim", systemImage: "safari").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private var linkCount: Int { SharedInbox.extractURLs(from: model.text).count }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $model.text)
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            HStack {
                TextField("File name", text: $model.fileName).textFieldStyle(.roundedBorder)
                Picker("Format", selection: $model.asMarkdown) {
                    Text(".txt").tag(false)
                    Text(".md").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
            Button { model.onSaveText() } label: {
                Label("Save to Library", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { model.onSendToTerminal() } label: {
                Label("Send to Terminal", systemImage: "terminal").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            if linkCount > 0 {
                Button { model.onSaveBookmarks() } label: {
                    Label(linkCount == 1 ? "Save as Bookmark" : "Save \(linkCount) Links as Bookmarks",
                          systemImage: "bookmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if model.link != nil {
                Button { model.onOpenLink() } label: {
                    Label("Open Link in Grim", systemImage: "safari").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - Controller

final class ShareViewController: UIViewController {

    /// Must match a scheme registered in the main app's Info.plist (CFBundleURLSchemes).
    private let appScheme = "grim"

    /// true: a shared link shows "Save Bookmark / Open in Grim" inside the extension.
    /// false: it opens Grim immediately and Grim asks Open in Browser / Save to Bookmarks.
    private static let askBeforeOpeningLinks = false

    private let model = ShareModel()
    private var session: CopySession?
    private var batch: URL?
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)

        model.onCancel = { [weak self] in self?.cancel() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { @MainActor in await process() }
    }

    // MARK: - Flow

    @MainActor
    private func process() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        let link = await extractLink()
        let text = await extractText()

        // A link: open it right away, unless it's buried in a longer text snippet.
        if let link {
            let hasURLAttachment = providers.contains {
                $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                    && !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }
            // Map apps share the name and address of a place together with its link.
            let isPlace = SharedInbox.isMapLink(link) && (text ?? "").count < 400
            if hasURLAttachment || text == nil || isPlace || isOnlyLink(text ?? "", link) {
                if Self.askBeforeOpeningLinks {
                    showLinkChoices(link)
                } else {
                    await openLink(link)
                }
                return
            }
        }

        // Files.
        let fileProviders = providers.filter(isFileProvider)
        if link == nil, !fileProviders.isEmpty {
            await importFiles(fileProviders)
            return
        }

        // Text snippet.
        if let text, !text.isEmpty {
            showTextChoices(text, link: link)
            return
        }

        fail("Nothing to import. Share a link, text, or a file.")
    }

    // MARK: - Link

    @MainActor
    private func openLink(_ link: URL) async {
        guard let deepLink = makeDeepLink(for: link) else {
            fail("Couldn't build a link to open in the app.")
            return
        }
        await handOff(deepLink, done: "Opening Grim…", fallback: "Couldn't open the app from here.")
    }

    @MainActor
    private func showLinkChoices(_ link: URL) {
        model.link = link
        model.text = link.absoluteString
        model.linkOnly = true
        model.onSaveBookmarks = { [weak self] in self?.saveBookmarks() }
        model.onOpenLink = { [weak self] in
            guard let self else { return }
            Task { @MainActor in await self.openLink(link) }
        }
        model.phase = .choose
    }

    // MARK: - Text

    @MainActor
    private func showTextChoices(_ text: String, link: URL?) {
        model.text = text
        model.link = link
        model.fileName = SharedInbox.suggestedTextName(for: text)
        model.asMarkdown = SharedInbox.looksLikeMarkdown(text)

        model.onSaveText = { [weak self] in self?.saveText() }
        model.onSendToTerminal = { [weak self] in self?.sendToTerminal() }
        model.onSaveBookmarks = { [weak self] in self?.saveBookmarks() }
        model.onOpenLink = { [weak self] in
            guard let self, let link = self.model.link else { return }
            Task { @MainActor in await self.openLink(link) }
        }
        model.phase = .choose
    }

    @MainActor
    private func saveText() {
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            let batch = try SharedInbox.makeBatch()
            try SharedInbox.writeText(text, name: model.fileName, markdown: model.asMarkdown, into: batch)
            try SharedInbox.finish(batch)
        } catch {
            fail(error.localizedDescription)
            return
        }
        Task { @MainActor in
            await handOff(URL(string: "\(appScheme)://import"),
                          done: "Saved. Opening Grim…",
                          fallback: "Saved. Open Grim to finish importing.")
        }
    }

    @MainActor
    private func saveBookmarks() {
        let urls = SharedInbox.extractURLs(from: model.text)
        guard !urls.isEmpty else { return }
        do { try SharedInbox.stageBookmarks(urls) } catch {
            fail(error.localizedDescription)
            return
        }
        // Stays in the app you shared from: Grim imports the queue next time it opens.
        let count = urls.count
        Task { @MainActor in
            model.phase = .done(count == 1 ? "Bookmark saved" : "Saved \(count) bookmarks")
            try? await Task.sleep(nanoseconds: 800_000_000)
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    @MainActor
    private func sendToTerminal() {
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do { try SharedInbox.stageTerminalText(text) } catch {
            fail(error.localizedDescription)
            return
        }
        Task { @MainActor in
            await handOff(URL(string: "\(appScheme)://terminal"),
                          done: "Sent. Opening Grim…",
                          fallback: "Saved for the terminal. Open Grim to use it.")
        }
    }

    // MARK: - Files

    /// Copies into a ".incoming" batch (invisible to the app), then renames it to publish
    /// the whole batch at once, so the app never imports half-written files.
    @MainActor
    private func importFiles(_ providers: [NSItemProvider]) async {
        let batch: URL
        do { batch = try SharedInbox.makeBatch() } catch {
            fail(error.localizedDescription)
            return
        }
        self.batch = batch

        let session = CopySession(reason: "Copying shared files into Grim")
        self.session = session
        defer { session.end() }

        model.fileNames = providers.map { $0.suggestedName ?? "File" }
        model.progress = 0
        model.phase = .working

        let total = Double(providers.count)
        var copied = 0
        for (index, provider) in providers.enumerated() {
            if session.isCancelled { return }
            model.currentIndex = index
            do {
                _ = try await ShareFileCopier.copy(provider, into: batch, session: session) { [weak model] fraction in
                    Task { @MainActor in model?.progress = (Double(index) + fraction) / total }
                }
                copied += 1
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: batch)
                return
            } catch {
                continue
            }
            model.progress = Double(index + 1) / total
        }
        if session.isCancelled { return }

        guard copied > 0 else {
            try? FileManager.default.removeItem(at: batch)
            fail("Couldn't read the shared file.")
            return
        }

        do { try SharedInbox.finish(batch) } catch {
            fail(error.localizedDescription)
            return
        }
        self.batch = nil

        await handOff(URL(string: "\(appScheme)://import"),
                      done: "Done. Opening Grim…",
                      fallback: "Files saved. Open Grim to finish importing them.")
    }

    /// Real files (Files app, Photos, other apps), not plain text or web links.
    private func isFileProvider(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return true }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { return false }
        return provider.hasItemConformingToTypeIdentifier(UTType.data.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.item.identifier)
    }

    // MARK: - Cancel / finish

    @MainActor
    private func cancel() {
        session?.cancel()
        if let batch { try? FileManager.default.removeItem(at: batch) }
        extensionContext?.cancelRequest(withError: NSError(domain: "ShareExtension", code: 0))
    }

    /// Opens the host app (if possible), shows the result briefly, then closes the extension.
    @MainActor
    private func handOff(_ url: URL?, done: String, fallback: String) async {
        if let url, openHostApp(url) {
            model.phase = .done(done)
            // Give the system a moment to start the app switch before closing.
            try? await Task.sleep(nanoseconds: 400_000_000)
        } else {
            model.phase = .done(fallback)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func makeDeepLink(for link: URL) -> URL? {
        // Encode everything except letters/digits so '&', '=', '?' and '#' in the
        // shared link survive as part of a single query value.
        guard let encoded = link.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "\(appScheme)://open?url=\(encoded)")
    }

    // MARK: - Link / text extraction

    private func extractLink() async -> URL? {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        // 1. A real URL attachment (Safari, most apps).
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let value = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
               let url = webURL(from: value) {
                return url
            }
        }

        // 2. Plain text containing a link (Notes, Messages, Mail...).
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier),
               let url = webURL(from: value) {
                return url
            }
        }

        // 3. Some apps only fill in the attributed text of the item.
        for item in items {
            if let text = item.attributedContentText?.string, let url = firstLink(in: text) {
                return url
            }
        }
        return nil
    }

    /// Shared text (not a file's contents): plain-text attachments, else the item's attributed text.
    private func extractText() async -> String? {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        for provider in providers
        where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            guard let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) else { continue }
            var text: String?
            if let string = value as? String { text = string }
            else if let data = value as? Data { text = String(data: data, encoding: .utf8) }
            if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }

        for item in items {
            if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
        }
        return nil
    }

    /// True when the text is just the link (possibly without a scheme), nothing else worth saving.
    private func isOnlyLink(_ text: String, _ link: URL) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains(where: \.isWhitespace) { return true }
        return trimmed.replacingOccurrences(of: link.absoluteString, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func webURL(from value: NSSecureCoding?) -> URL? {
        if let url = value as? URL { return isWeb(url) ? url : nil }
        if let text = value as? String { return firstLink(in: text) }
        if let data = value as? Data, let text = String(data: data, encoding: .utf8) { return firstLink(in: text) }
        return nil
    }

    private func firstLink(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, options: [], range: range) ?? [] {
            if let url = match.url, isWeb(url) { return url }
        }
        return nil
    }

    private func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    // MARK: - Opening the host app

    /// Share extensions can't call UIApplication.shared, but the real UIApplication
    /// instance sits in the responder chain and can open the app's URL scheme.
    private func openHostApp(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    // MARK: - Errors

    @MainActor
    private func fail(_ message: String) {
        model.phase = .failed(message)
    }
}

// MARK: - Background-safe copying

/// Keeps the extension alive while copying (performExpiringActivity) and carries cancellation.
/// If iOS is about to suspend the extension, the session is cancelled and the unfinished
/// ".incoming" batch is left for the app to clean up once it goes stale.
final class CopySession: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let gate = DispatchSemaphore(value: 0)

    init(reason: String) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { [weak self] expired in
            guard let self else { return }
            if expired { self.cancel() } else { self.gate.wait() }
        }
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    /// Releases the activity assertion. Call exactly once when the work is over.
    func end() { gate.signal() }
}

enum ShareFileCopier {

    /// Copies the real file into `folder`. Prefers the file behind a file URL (streamed, with
    /// progress); otherwise moves a concrete representation (never bare public.file-url).
    static func copy(_ provider: NSItemProvider, into folder: URL, session: CopySession,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> URL {

        // 1. File URL attachment (Files app, "Open in", iCloud Drive).
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
           let source = fileURL(from: item) {
            do {
                return try await Task.detached {
                    try coordinatedCopy(source, into: folder, session: session, progress: progress)
                }.value
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // fall through to the representation route
            }
        }

        // 2. Concrete representations, most specific first; skip url/file-url types.
        let types = provider.registeredContentTypes.filter {
            $0 != .fileURL && $0 != .url && !$0.conforms(to: .url)
        }
        let ordered = types.filter { $0.conforms(to: .data) } + types.filter { !$0.conforms(to: .data) }
        var lastError: Error = CocoaError(.fileReadUnknown)
        for type in ordered + [UTType.data] {
            if session.isCancelled { throw CancellationError() }
            do {
                return try await loadRepresentation(provider, type: type, into: folder, progress: progress)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func fileURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL, url.isFileURL { return url }
        if let data = item as? Data,
           let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { return url }
        if let text = item as? String, let url = URL(string: text), url.isFileURL { return url }
        return nil
    }

    /// Security-scoped + coordinated copy (files, folders, iCloud placeholders).
    private static func coordinatedCopy(_ source: URL, into folder: URL, session: CopySession,
                                        progress: @Sendable (Double) -> Void) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let destination = SharedInbox.uniqueURL(in: folder, name: source.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readURL in
            do {
                let isDirectory = (try? readURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                if isDirectory {
                    try FileManager.default.copyItem(at: readURL, to: destination)
                } else {
                    try stream(readURL, to: destination, session: session, progress: progress)
                }
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError ?? copyError {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    /// 4 MB chunks: bounded memory (extensions are killed around ~120 MB) and real progress.
    private static func stream(_ source: URL, to destination: URL, session: CopySession,
                               progress: @Sendable (Double) -> Void) throws {
        let total = Double((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }

        var written = 0.0
        var finished = false
        while !finished {
            if session.isCancelled { throw CancellationError() }
            try autoreleasepool {
                let chunk = try input.read(upToCount: 4 * 1024 * 1024) ?? Data()
                if chunk.isEmpty { finished = true; return }
                try output.write(contentsOf: chunk)
                written += Double(chunk.count)
                if total > 0 { progress(min(written / total, 1)) }
            }
        }
    }

    private final class ObservationHolder: @unchecked Sendable {
        var observation: NSKeyValueObservation?
    }

    /// The system's temp copy lives in our sandbox, so moving it into the batch is instant
    /// (no second copy of a big file); copy is the fallback.
    private static func loadRepresentation(_ provider: NSItemProvider, type: UTType, into folder: URL,
                                           progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let holder = ObservationHolder()
        return try await withCheckedThrowingContinuation { continuation in
            let loading = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                holder.observation = nil
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    var name = url.lastPathComponent
                    if let suggested = provider.suggestedName, !suggested.isEmpty {
                        let ext = url.pathExtension
                        name = (ext.isEmpty || suggested.hasSuffix("." + ext)) ? suggested : "\(suggested).\(ext)"
                    }
                    let destination = SharedInbox.uniqueURL(in: folder, name: name)
                    do { try FileManager.default.moveItem(at: url, to: destination) }
                    catch { try FileManager.default.copyItem(at: url, to: destination) }
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            holder.observation = loading.observe(\.fractionCompleted) { value, _ in
                progress(value.fractionCompleted)
            }
        }
    }
}
