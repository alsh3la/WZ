//
//  CFSiteFile.swift
//  Grim
//
//  Created by rs on 23/11/2026.
//


//
//  CFWorkersAssets.swift
//  Grim · Cloudflare Workers
//
//  "Upload Site": static files (index.html, .js, .css, images…) attached to a Worker as static assets
//  (Cloudflare Direct Upload, works on the free plan; asset requests don't count against the daily limit).
//
//    1. POST /accounts/{a}/workers/scripts/{n}/assets-upload-session  {"manifest": {"/path": {hash, size}}}
//       → upload JWT + buckets of hashes Cloudflare doesn't have yet (empty: nothing to upload)
//    2. POST /accounts/{a}/workers/assets/upload?base64=true          (Bearer = the upload JWT, NOT the API token)
//       one form field per hash = base64 content → the last answer carries the completion JWT
//    3. PUT  /accounts/{a}/workers/scripts/{n}?bindings_inherit=strict
//       metadata: main_module, compatibility date / flags kept, every existing binding as {"type": "inherit"},
//       an assets binding, assets: {jwt, config: {html_handling, not_found_handling}}
//
//  The Worker's existing code is uploaded again unchanged ("Keep this Worker's code"), or replaced by a tiny
//  module that serves the files ("Files only"). KV bindings and secrets are inherited; with
//  bindings_inherit=strict the deploy fails instead of dropping one. Nothing is changed if a step fails.
//

import CryptoKit
import Foundation
import UniformTypeIdentifiers
import SwiftUI

// MARK: - Files

nonisolated struct CFSiteFile: Sendable, Identifiable, Hashable {
    /// "/index.html", "/js/app.js"
    let path: String
    let data: Data
    let mime: String
    /// First 16 bytes of SHA-256, hex (32 characters), as the Direct Upload manifest expects.
    let hash: String
    var id: String { path }
    var size: Int { data.count }

    init(path: String, data: Data) {
        self.path = path
        self.data = data
        let ext = (path as NSString).pathExtension
        self.mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        self.hash = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum CFSiteReader {
    /// Reads picked files and folders. A file goes to "/<name>"; a folder's contents keep their paths relative
    /// to the folder ("site/js/app.js" → "/js/app.js"). Hidden files (.DS_Store, .git…) are skipped.
    /// Later picks win on the same path.
    static func read(_ urls: [URL]) throws -> [CFSiteFile] {
        var byPath: [String: CFSiteFile] = [:]
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let root = url.standardizedFileURL.path
                let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let file = items?.nextObject() as? URL {
                    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                    var rel = String(file.standardizedFileURL.path.dropFirst(root.count))
                    if !rel.hasPrefix("/") { rel = "/" + rel }
                    byPath[rel] = CFSiteFile(path: rel, data: try Data(contentsOf: file))
                }
            } else if !url.lastPathComponent.hasPrefix(".") {
                let rel = "/" + url.lastPathComponent
                byPath[rel] = CFSiteFile(path: rel, data: try Data(contentsOf: url))
            }
        }
        return byPath.values.sorted { $0.path < $1.path }
    }
}

// MARK: - Deploy

nonisolated enum CFSiteNotFound: String, CaseIterable, Identifiable, Sendable {
    case none = "none", page404 = "404-page", spa = "single-page-application"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Run the Worker"
        case .page404: return "Show 404.html"
        case .spa: return "Single-Page App (index.html)"
        }
    }
}

nonisolated struct CFSiteResult: Sendable {
    let total: Int
    let uploaded: Int
    var unchanged: Int { total - uploaded }
}

/// Step text for the sheet; updated from the client actor.
@MainActor
@Observable
final class CFUploadProgress {
    private(set) var text = ""
    func set(_ t: String) { text = t }
}

extension CFWorkersAPI {
    private struct SettingsDTO: Decodable {
        struct Binding: Decodable { let name: String; let type: String }
        let bindings: [Binding]?
        let compatibility_date: String?
        let compatibility_flags: [String]?
    }

    private struct SessionDTO: Decodable {
        let jwt: String?
        let buckets: [[String]]?
    }

    private struct CompletionDTO: Decodable { let jwt: String? }

    /// Static files into the Worker. `keepCode`: re-upload its current module unchanged; otherwise replace it with
    /// a module that only serves the files.
    func deploySite(_ script: CFWorkerScript, files: [CFSiteFile], keepCode: Bool,
                    notFound: CFSiteNotFound, progress: CFUploadProgress) async throws -> CFSiteResult {
        guard !files.isEmpty else { throw CFWorkersError.decoding("no files picked") }
        let a = try await CFWorkersAccount.resolve()
        let name = script.id

        // Current settings: bindings to inherit, compatibility date / flags to keep.
        await progress.set("Reading the Worker's settings…")
        let settings = try await json(SettingsDTO.self, "GET", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/settings")
        let assetsName = settings.bindings?.first { $0.type == "assets" }?.name ?? "ASSETS"

        // Main module.
        let mainName: String
        let mainCode: String
        if keepCode {
            await progress.set("Reading the Worker's code…")
            let code = try await self.code(name, hasModules: script.has_modules)
            guard code.editable, code.isModule else { throw CFWorkersError.cannotKeepCode }
            mainName = code.fileName
            mainCode = code.text
        } else {
            mainName = "worker.js"
            mainCode = """
            export default {
              async fetch(request, env) {
                return env.\(assetsName).fetch(request);
              },
            };
            """
        }

        // 1. Manifest.
        await progress.set("Checking \(files.count) file\(files.count == 1 ? "" : "s")…")
        var manifest: [String: [String: Any]] = [:]
        var byHash: [String: CFSiteFile] = [:]
        for f in files {
            manifest[f.path] = ["hash": f.hash, "size": f.size]
            byHash[f.hash] = f
        }
        let sessionBody = try JSONSerialization.data(withJSONObject: ["manifest": manifest])
        let session = try await json(SessionDTO.self, "POST",
                                     "/accounts/\(a)/workers/scripts/\(Self.seg(name))/assets-upload-session",
                                     body: sessionBody, contentType: "application/json")
        guard let uploadToken = session.jwt else { throw CFWorkersError.decoding("upload session") }

        // 2. Upload what Cloudflare doesn't have.
        let buckets = (session.buckets ?? []).filter { !$0.isEmpty }
        let needed = buckets.reduce(0) { $0 + $1.count }
        var completion: String? = buckets.isEmpty ? uploadToken : nil
        var sent = 0
        for bucket in buckets {
            await progress.set("Uploading \(min(sent + bucket.count, needed)) of \(needed) new file\(needed == 1 ? "" : "s")…")
            var form = Multipart()
            for hash in bucket {
                guard let f = byHash[hash] else { continue }
                form.field(hash, value: Data(f.data.base64EncodedString().utf8), type: f.mime)
            }
            let jwt = try await uploadAssets(form, account: a, token: uploadToken)
            if let jwt { completion = jwt }
            sent += bucket.count
        }
        guard let completion else { throw CFWorkersError.decoding("no completion token after the upload") }

        // 3. Deploy: same code (or the files-only module), every binding inherited, plus assets.
        await progress.set("Deploying…")
        var bindings: [[String: Any]] = (settings.bindings ?? [])
            .filter { $0.type != "assets" }
            .map { ["type": "inherit", "name": $0.name] }
        bindings.append(["type": "assets", "name": assetsName])
        var meta: [String: Any] = [
            "main_module": mainName,
            "compatibility_date": settings.compatibility_date ?? script.compatibility_date ?? CFWorkersDates.today,
            "bindings": bindings,
            "assets": ["jwt": completion,
                       "config": ["html_handling": "auto-trailing-slash", "not_found_handling": notFound.rawValue]],
        ]
        if let flags = settings.compatibility_flags, !flags.isEmpty { meta["compatibility_flags"] = flags }
        var form = Multipart()
        form.json("metadata", meta)
        form.file(mainName, data: Data(mainCode.utf8), type: "application/javascript+module")
        _ = try await raw("PUT", "/accounts/\(a)/workers/scripts/\(Self.seg(name))?bindings_inherit=strict",
                          body: form.finish(), headers: ["Content-Type": form.contentType])
        return CFSiteResult(total: files.count, uploaded: needed)
    }

    /// Step 2 call. Uses the short-lived upload JWT (never the API token). Returns a completion JWT when present.
    private func uploadAssets(_ form: Multipart, account: String, token: String) async throws -> String? {
        guard let url = URL(string: Self.base + "/accounts/\(account)/workers/assets/upload?base64=true") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        req.httpBody = form.finish()
        req.timeoutInterval = 120
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let errors = (try? JSONDecoder().decode(ErrorsOnly.self, from: data))?.errors ?? []
            let message = errors.compactMap(\.message).joined(separator: " · ")
            throw CFWorkersError.api(http.statusCode, message.isEmpty ? "Upload failed (HTTP \(http.statusCode))." : message)
        }
        return (try? JSONDecoder().decode(Envelope<CompletionDTO>.self, from: data))?.result?.jwt
    }
}

// MARK: - Sheet

struct CFUploadSiteSheet: View {
    let script: CFWorkerScript
    let siteURL: URL?
    var onDone: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @Environment(\.openURL) private var openURL

    @State private var files: [CFSiteFile] = []
    @State private var picking = false
    @State private var readError: String?
    @State private var keepCode = true
    @State private var notFound: CFSiteNotFound = .none
    @State private var progress = CFUploadProgress()
    @State private var working = false
    @State private var error: String?
    @State private var result: CFSiteResult?

    private var totalSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(files.reduce(0) { $0 + $1.size }), countStyle: .file)
    }
    private var hasIndex: Bool { files.contains { $0.path.lowercased() == "/index.html" } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: {
                        Label(files.isEmpty ? "Choose Files or a Folder…" : "Add More…", systemImage: "folder.badge.plus")
                    }
                    .disabled(working)
                    ForEach(files) { f in
                        HStack {
                            Text(f.path).font(.system(.subheadline, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file))
                                .font(.footnote).foregroundColor(.secondary)
                        }
                        .swipeActions { Button(role: .destructive) { files.removeAll { $0.id == f.id } } label: { Label("Remove", systemImage: "trash") } }
                    }
                    if let readError { Text(readError).font(.footnote).foregroundColor(tokens.colors.destructive) }
                } header: {
                    Text(files.isEmpty ? "Files" : "Files · \(files.count) · \(totalSize)")
                } footer: {
                    Text(files.isEmpty
                         ? "Pick index.html and your .js / .css files, or a whole folder (its sub-folders keep their paths)."
                         : hasIndex ? "index.html is served at /. Swipe a file to remove it."
                                    : "No index.html: / won't show a page unless the Worker answers it.")
                }

                Section {
                    Picker("Code", selection: $keepCode) {
                        Text("Keep This Worker's Code").tag(true)
                        Text("Files Only").tag(false)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Worker Code")
                } footer: {
                    Text(keepCode
                         ? "Files that match a path are served directly; everything else still runs your code."
                         : "Replaces the code with a small module that only serves the files. Secrets and KV bindings stay.")
                }

                Section {
                    Picker("Missing Paths", selection: $notFound) {
                        ForEach(CFSiteNotFound.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("What a path with no matching file gets.")
                }

                if working || result != nil || error != nil {
                    Section("Status") {
                        if working {
                            HStack { ProgressView(); Text(progress.text).foregroundColor(.secondary) }
                        }
                        if let result {
                            Label("Live · \(result.total) file\(result.total == 1 ? "" : "s"), \(result.uploaded) uploaded, \(result.unchanged) unchanged",
                                  systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            if let siteURL {
                                Button { openURL(siteURL) } label: { Label("Open Site", systemImage: "safari") }
                            }
                        }
                        if let error {
                            Text(error).foregroundColor(tokens.colors.destructive)
                        }
                    }
                }
            }
            .navigationTitle("Upload Site")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { deploy() } label: {
                        if working { ProgressView() } else { Text("Deploy").bold() }
                    }
                    .disabled(files.isEmpty || working)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { r in
                switch r {
                case .success(let urls):
                    do {
                        let picked = try CFSiteReader.read(urls)
                        var merged = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
                        for f in picked { merged[f.path] = f }
                        files = merged.values.sorted { $0.path < $1.path }
                        readError = picked.isEmpty ? "Nothing readable in that selection." : nil
                        result = nil
                    } catch {
                        readError = CFWorkersModel.message(error)
                    }
                case .failure(let e):
                    readError = CFWorkersModel.message(e)
                }
            }
            .interactiveDismissDisabled(working)
        }
        .preferredColorScheme(.dark)
    }

    private func deploy() {
        working = true
        error = nil
        result = nil
        let files = self.files, keep = keepCode, nf = notFound, progress = self.progress, script = self.script
        Task {
            defer { working = false }
            do {
                result = try await CFWorkersAPI.shared.deploySite(script, files: files, keepCode: keep,
                                                                  notFound: nf, progress: progress)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDone()
            } catch {
                self.error = CFWorkersModel.message(error)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}
