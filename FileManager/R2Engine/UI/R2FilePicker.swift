//
//  R2FilePicker.swift
//  R2Engine
//
//  Two pickers, both returning files STAGED ON DISK (never loaded into memory):
//    • R2DocumentPicker — UIDocumentPickerViewController: ANY file type (Files app, iCloud,
//      other providers).
//    • R2PhotoPicker    — PHPickerViewController: photos & videos from the library, with
//      their real filenames.
//
//  The previous picker was PHPicker-only with `.anyOf([.images, .videos, .audio, .other])`
//  (not valid API), could not pick documents, loaded up to 50 MB into RAM, and named every
//  provider-data item "file" — so multi-selects overwrote each other.
//

import Foundation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Picked file

public struct R2PickedFile: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let contentType: String
    public let fileURL: URL
    public let size: Int64

    public init(name: String, contentType: String, fileURL: URL, size: Int64) {
        self.name = name
        self.contentType = contentType
        self.fileURL = fileURL
        self.size = size
    }

    /// Wraps a file that already lives in our sandbox (document picker `asCopy` output).
    static func make(at url: URL) -> R2PickedFile? {
        guard let size = fileSize(url) else { return nil }
        return R2PickedFile(name: Self.sanitized(url.lastPathComponent),
                            contentType: mime(forExtension: url.pathExtension),
                            fileURL: url, size: size)
    }

    /// Copies a provider-owned temp file (deleted when the callback returns) into our own
    /// temp folder, keeping a sensible, extension-bearing name.
    static func stage(copying source: URL, suggestedName: String?) -> R2PickedFile? {
        var name = sanitized(suggestedName ?? source.lastPathComponent)
        if (name as NSString).pathExtension.isEmpty, !source.pathExtension.isEmpty {
            name += "." + source.pathExtension
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r2pick-\(UUID().uuidString)")
        let dest = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: dest)
        } catch { return nil }
        guard let size = fileSize(dest) else { return nil }
        return R2PickedFile(name: name, contentType: mime(forExtension: dest.pathExtension),
                            fileURL: dest, size: size)
    }

    /// Removes the staged file (and its private staging folder).
    func discard() {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        let parent = fileURL.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix("r2pick-") { try? fm.removeItem(at: parent) }
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attrs[.size] as? NSNumber)?.int64Value
    }

    private static func mime(forExtension ext: String) -> String {
        UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    private static func sanitized(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").r2Trimmed
        return cleaned.isEmpty ? "file" : cleaned
    }
}

// MARK: - Document picker (any type)

public struct R2DocumentPicker: UIViewControllerRepresentable {

    public let onSelect: (Result<[R2PickedFile], R2Error>) -> Void

    public init(onSelect: @escaping (Result<[R2PickedFile], R2Error>) -> Void) {
        self.onSelect = onSelect
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // asCopy: the system hands us sandbox copies, so no security-scoped bookkeeping.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(onSelect) }

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSelect: (Result<[R2PickedFile], R2Error>) -> Void
        init(_ onSelect: @escaping (Result<[R2PickedFile], R2Error>) -> Void) { self.onSelect = onSelect }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let files = urls.compactMap { R2PickedFile.make(at: $0) }
            if files.isEmpty && !urls.isEmpty {
                onSelect(.failure(.ioError("Couldn't read the selected files.")))
            } else {
                onSelect(.success(files))
            }
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onSelect(.success([]))
        }
    }
}

// MARK: - Photo picker

public struct R2PhotoPicker: UIViewControllerRepresentable {

    public let onSelect: (Result<[R2PickedFile], R2Error>) -> Void

    public init(onSelect: @escaping (Result<[R2PickedFile], R2Error>) -> Void) {
        self.onSelect = onSelect
    }

    public func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 0                               // unlimited
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current      // don't transcode (keeps HEIC / original video)
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(onSelect) }

    public final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onSelect: (Result<[R2PickedFile], R2Error>) -> Void
        init(_ onSelect: @escaping (Result<[R2PickedFile], R2Error>) -> Void) { self.onSelect = onSelect }

        public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { onSelect(.success([])); return }
            Task {
                var files: [R2PickedFile] = []
                for r in results {
                    if let f = await Self.load(r) { files.append(f) }
                }
                await MainActor.run {
                    if files.isEmpty { self.onSelect(.failure(.ioError("Couldn't read the selected items."))) }
                    else { self.onSelect(.success(files)) }
                }
            }
        }

        private static func load(_ result: PHPickerResult) async -> R2PickedFile? {
            let provider = result.itemProvider
            let ids = provider.registeredTypeIdentifiers
            let type = ids.first(where: {
                guard let t = UTType($0) else { return false }
                return t.conforms(to: .image) || t.conforms(to: .movie)
            }) ?? ids.first
            guard let type else { return nil }
            return await withCheckedContinuation { (cont: CheckedContinuation<R2PickedFile?, Never>) in
                // The handler runs exactly once; the file is removed when it returns → copy inside.
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    guard let url else { cont.resume(returning: nil); return }
                    cont.resume(returning: R2PickedFile.stage(copying: url, suggestedName: provider.suggestedName))
                }
            }
        }
    }
}