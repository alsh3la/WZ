//
//  ShareViewController.swift
//  Share Extension target ("Open in Grim")
//
//  Receives a URL (or text containing a link) from the iOS share sheet and
//  hands it to the main app through its custom URL scheme:
//      grim://open?url=<percent-encoded link>
//  There is no UI: the extension finds the link, launches the app, and closes.
//

import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {

    /// Must match a scheme registered in the main app's Info.plist (CFBundleURLSchemes).
    private let appScheme = "grim"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in await process() }
    }

    // MARK: - Flow

    @MainActor
    private func process() async {
        guard let link = await extractLink() else {
            await processFiles()
            return
        }
        guard let deepLink = makeDeepLink(for: link) else {
            fail("Couldn't build a link to open in the app.")
            return
        }
        if openHostApp(deepLink) {
            // Give the system a moment to start the app switch before closing.
            try? await Task.sleep(nanoseconds: 300_000_000)
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            fail("Couldn't open the app from here.")
        }
    }

    // MARK: - File import

    /// No web link was shared: copy any shared files into the App Group inbox,
    /// then open the app so it moves them into Documents.
    @MainActor
    private func processFiles() async {
        let providers = ((extensionContext?.inputItems as? [NSExtensionItem]) ?? [])
            .flatMap { $0.attachments ?? [] }
            .filter(isFileProvider)

        guard !providers.isEmpty else {
            fail("Nothing to import. Share a link or a file.")
            return
        }

        let batch: URL
        do { batch = try SharedInbox.makeBatch() } catch {
            fail(error.localizedDescription)
            return
        }

        var copied = 0
        for provider in providers {
            if (try? await copyFile(from: provider, into: batch)) != nil { copied += 1 }
        }
        guard copied > 0 else {
            try? FileManager.default.removeItem(at: batch)
            fail("Couldn't read the shared file.")
            return
        }

        guard let importLink = URL(string: "\(appScheme)://import"), openHostApp(importLink) else {
            // The files stay in the inbox and are imported the next time the app opens.
            fail("Files saved. Open the app to finish importing them.")
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Real files (Files app, Photos, other apps), not plain text or web links.
    private func isFileProvider(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return true }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { return false }
        return provider.hasItemConformingToTypeIdentifier(UTType.data.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.item.identifier)
    }

    /// Copies the file inside the completion handler (the system deletes its temp copy afterwards).
    private func copyFile(from provider: NSItemProvider, into folder: URL) async throws -> URL {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .data) }
            ?? provider.registeredContentTypes.first
            ?? UTType.item
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    let destination = SharedInbox.uniqueURL(in: folder, name: url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeDeepLink(for link: URL) -> URL? {
        // Encode everything except letters/digits so '&', '=', '?' and '#' in the
        // shared link survive as part of a single query value.
        guard let encoded = link.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "\(appScheme)://open?url=\(encoded)")
    }

    // MARK: - Link extraction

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

    private func fail(_ message: String) {
        let alert = UIAlertController(title: "Can't Open", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: "ShareExtension", code: 1))
        })
        present(alert, animated: true)
    }
}
