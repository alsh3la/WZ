//
//  DriveItemBatch.swift
//  Grim
//
//  Created by rs on 04/11/2026.
//


//
//  DriveManage.swift
//  Grim
//
//  Google Drive: multi-select bar, share link sheet, details (Get Info) sheet, and the API calls behind them.
//  Preview lives in DrivePreview.swift.
//

import SwiftUI
import UIKit

// MARK: - Batch wrapper (sheet / dialog item)

struct DriveItemBatch: Identifiable {
    let id = UUID()
    let items: [DriveItem]
}

// MARK: - DriveItem helpers

enum DrivePreviewKind { case media, document, none }

extension DriveItem {
    private static let mediaExts: Set<String> = [
        "mkv", "mp4", "mov", "avi", "m4v", "webm", "ts", "flv", "wmv", "mpg", "mpeg", "3gp",
        "mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "wma",
    ]

    /// How a tap can show this item without saving it to the Library.
    var previewKind: DrivePreviewKind {
        if isFolder { return .none }
        let ext = (name as NSString).pathExtension.lowercased()
        if mimeType.hasPrefix("video/") || mimeType.hasPrefix("audio/") || Self.mediaExts.contains(ext) { return .media }
        if isGoogleDoc { return export != nil ? .document : .none }
        if mimeType.hasPrefix("image/") || mimeType.hasPrefix("text/") || mimeType == "application/pdf"
            || mimeType == "application/json" || mimeType == "application/rtf"
            || mimeType.hasPrefix("application/vnd.openxmlformats-officedocument")
            || mimeType.hasPrefix("application/vnd.ms-") || mimeType == "application/msword"
            || mimeType.hasPrefix("application/vnd.apple.") { return .document }
        return .none
    }

    var kindLabel: String {
        if isFolder { return "Folder" }
        if isGoogleDoc {
            return mimeType.replacingOccurrences(of: "application/vnd.google-apps.", with: "Google ").capitalized
        }
        return mimeType
    }
}

// MARK: - API

extension GoogleDriveAPI {
    private static let files = "https://www.googleapis.com/drive/v3/files/"

    // MARK: Details

    struct Details: Decodable {
        struct User: Decodable { let displayName: String?; let emailAddress: String? }
        let id: String
        let name: String
        let mimeType: String
        let size: String?
        let createdTime: String?
        let modifiedTime: String?
        let owners: [User]?
        let lastModifyingUser: User?
        let parents: [String]?
        let webViewLink: String?
        let shared: Bool?
        let md5Checksum: String?
        let quotaBytesUsed: String?
        let description: String?
    }

    static func details(_ id: String) async throws -> Details {
        var c = URLComponents(string: files + id)!
        c.queryItems = [
            .init(name: "fields", value: "id,name,mimeType,size,createdTime,modifiedTime,owners(displayName,emailAddress),lastModifyingUser(displayName,emailAddress),parents,webViewLink,shared,md5Checksum,quotaBytesUsed,description"),
            .init(name: "supportsAllDrives", value: "true"),
        ]
        let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(resp, data: data)
        return try JSONDecoder().decode(Details.self, from: data)
    }

    /// "My Drive / Projects / 2024" for a file's parent chain. Stops quietly when a parent can't be read.
    static func path(ofParents parents: [String]?) async -> String {
        struct Node: Decodable { let name: String?; let parents: [String]? }
        var names: [String] = []
        var next = parents?.first
        var guardCount = 0
        while let id = next, guardCount < 12 {
            guardCount += 1
            var c = URLComponents(string: files + id)!
            c.queryItems = [.init(name: "fields", value: "name,parents"), .init(name: "supportsAllDrives", value: "true")]
            guard let req = try? await request(c.url!),
                  let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let node = try? JSONDecoder().decode(Node.self, from: data) else { break }
            names.insert(node.name ?? "…", at: 0)
            next = node.parents?.first
        }
        return names.isEmpty ? "My Drive" : names.joined(separator: " / ")
    }

    // MARK: Link sharing

    struct LinkShare {
        var link: URL?
        /// Permission id of the "anyone with the link" entry, nil when link sharing is off.
        var anyoneID: String?
        var role: String?
    }

    static func linkShare(_ id: String) async throws -> LinkShare {
        struct Perm: Decodable { let id: String; let type: String?; let role: String? }
        struct Answer: Decodable { let webViewLink: String?; let permissions: [Perm]? }
        var c = URLComponents(string: files + id)!
        c.queryItems = [
            .init(name: "fields", value: "webViewLink,permissions(id,type,role)"),
            .init(name: "supportsAllDrives", value: "true"),
        ]
        let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(resp, data: data)
        let a = try JSONDecoder().decode(Answer.self, from: data)
        let anyone = a.permissions?.first { $0.type == "anyone" }
        return LinkShare(link: a.webViewLink.flatMap(URL.init(string:)), anyoneID: anyone?.id, role: anyone?.role)
    }

    /// Turns "anyone with the link" on (or changes its role: "reader" / "writer").
    static func enableLink(_ id: String, role: String, existing: String?) async throws {
        var r: URLRequest
        if let existing {
            r = try await request(URL(string: files + id + "/permissions/" + existing + "?supportsAllDrives=true")!)
            r.httpMethod = "PATCH"
            r.httpBody = try JSONSerialization.data(withJSONObject: ["role": role])
        } else {
            r = try await request(URL(string: files + id + "/permissions?supportsAllDrives=true")!)
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: ["role": role, "type": "anyone"])
        }
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await URLSession.shared.data(for: r)
        try check(resp, data: data)
    }

    static func disableLink(_ id: String, permissionID: String) async throws {
        var r = try await request(URL(string: files + id + "/permissions/" + permissionID + "?supportsAllDrives=true")!)
        r.httpMethod = "DELETE"
        let (data, resp) = try await URLSession.shared.data(for: r)
        try check(resp, data: data)
    }
}

// MARK: - Selection bar

struct DriveSelectionBar: View {
    @ObservedObject var ui: DriveUI
    @ObservedObject var model: DriveFolderModel

    private var count: Int { ui.selection.count }

    var body: some View {
        HStack(spacing: 6) {
            Button { ui.endSelecting() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                    Text(count == 0 ? "Select" : "\(count) selected")
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Capsule().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            action("checklist", "Select all") { ui.selectAll(model.items) }
            action("arrow.down.circle", "Download") { ui.downloadSelection() }.disabled(count == 0)
            action("arrow.turn.down.right", "Move") { ui.moveSelection() }.disabled(count == 0)
            action("link", "Share link") { ui.shareSelection() }.disabled(count != 1)
            action("trash", "Move to trash", tint: LibraryTheme.danger) { ui.trashSelection() }.disabled(count == 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Capsule().fill(LibraryTheme.bar))
        .overlay(Capsule().stroke(LibraryCloudTheme.tint.opacity(0.5), lineWidth: 1))
        .shadow(color: LibraryCloudTheme.tint.opacity(0.25), radius: 14)
    }

    private func action(_ symbol: String, _ label: String, tint: Color = .white,
                        _ run: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            run()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Share link sheet

struct DriveShareSheet: View {
    let item: DriveItem

    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var working = false
    @State private var link: URL?
    @State private var anyoneID: String?
    @State private var role = "reader"
    @State private var errorText: String?
    @State private var copied = false

    private var enabled: Bool { anyoneID != nil }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: "Share · Google Drive", title: item.name)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                if loading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            Image(systemName: enabled ? "globe" : "lock.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(LibraryTheme.accent)
                                .frame(width: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Anyone with the link")
                                    .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                                Text(enabled ? (role == "writer" ? "Anyone can view and edit" : "Anyone can view")
                                             : "Off · only people with access can open it")
                                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                            }
                            Spacer(minLength: 8)
                            if working { ProgressView() }
                            Toggle("", isOn: Binding(get: { enabled }, set: { setEnabled($0) }))
                                .labelsHidden()
                                .tint(LibraryTheme.accent)
                                .disabled(working)
                        }
                        if enabled {
                            Picker("", selection: Binding(get: { role }, set: { setRole($0) })) {
                                Text("Viewer").tag("reader")
                                Text("Editor").tag("writer")
                            }
                            .pickerStyle(.segmented)
                            .disabled(working)
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24))

                    if let link {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(link.absoluteString)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(LibraryTheme.secondary)
                                .lineLimit(3)
                                .textSelection(.enabled)
                            HStack(spacing: 10) {
                                Button {
                                    UIPasteboard.general.string = link.absoluteString
                                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    withAnimation { copied = true }
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.6))
                                        withAnimation { copied = false }
                                    }
                                } label: {
                                    Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 16).padding(.vertical, 9)
                                        .background(Capsule().fill(LibraryTheme.accent))
                                }
                                .buttonStyle(.plain)
                                ShareLink(item: link) {
                                    Label("Share…", systemImage: "square.and.arrow.up")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 16).padding(.vertical, 9)
                                        .background(Capsule().fill(Color.white.opacity(0.12)))
                                }
                                Spacer(minLength: 0)
                            }
                            if !enabled {
                                Text("Turn on “Anyone with the link” so people without access can open it.")
                                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(LibraryRowBackground())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24))
                    }

                    if let errorText {
                        Text(errorText).font(.system(size: 13)).foregroundColor(LibraryTheme.danger)
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
                }
            }
            .task { await reload() }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        do {
            let s = try await GoogleDriveAPI.linkShare(item.id)
            link = s.link
            anyoneID = s.anyoneID
            if let r = s.role { role = r }
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func setEnabled(_ on: Bool) {
        working = true
        errorText = nil
        Task {
            do {
                if on { try await GoogleDriveAPI.enableLink(item.id, role: role, existing: anyoneID) }
                else if let id = anyoneID { try await GoogleDriveAPI.disableLink(item.id, permissionID: id) }
            } catch {
                errorText = error.localizedDescription
            }
            await reload()
            working = false
        }
    }

    private func setRole(_ new: String) {
        guard new != role else { return }
        role = new
        guard let id = anyoneID else { return }
        working = true
        errorText = nil
        Task {
            do { try await GoogleDriveAPI.enableLink(item.id, role: new, existing: id) }
            catch { errorText = error.localizedDescription }
            await reload()
            working = false
        }
    }
}

// MARK: - Details sheet

struct DriveDetailsSheet: View {
    let item: DriveItem
    @ObservedObject var ui: DriveUI

    @Environment(\.dismiss) private var dismiss
    @State private var details: GoogleDriveAPI.Details?
    @State private var location: String?
    @State private var errorText: String?
    @State private var loading = true

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func date(_ s: String?) -> String? {
        guard let s, let d = iso.date(from: s) ?? isoPlain.date(from: s) else { return nil }
        return d.formatted(date: .long, time: .shortened)
    }

    private static func person(_ u: GoogleDriveAPI.Details.User?) -> String? {
        guard let u else { return nil }
        let parts = [u.displayName, u.emailAddress.map { "(\($0))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var rows: [(String, String)] {
        var out: [(String, String)] = [("Name", details?.name ?? item.name), ("Kind", item.kindLabel)]
        if !item.isFolder {
            if let n = Int64(details?.size ?? item.size ?? "") {
                let nice = ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
                out.append(("Size", "\(nice) · \(n.formatted()) bytes"))
            }
            if let q = Int64(details?.quotaBytesUsed ?? ""), q > 0 {
                out.append(("Storage used", ByteCountFormatter.string(fromByteCount: q, countStyle: .file)))
            }
        }
        if let location { out.append(("Location", location)) }
        if let d = details {
            if let o = Self.person(d.owners?.first) { out.append(("Owner", o)) }
            if let c = Self.date(d.createdTime) { out.append(("Created", c)) }
            if let m = Self.date(d.modifiedTime) { out.append(("Modified", m)) }
            if let by = Self.person(d.lastModifyingUser) { out.append(("Modified by", by)) }
            out.append(("Shared", d.shared == true ? "Yes" : "No"))
            if let desc = d.description, !desc.isEmpty { out.append(("Description", desc)) }
            if let md5 = d.md5Checksum { out.append(("MD5", md5)) }
        }
        out.append(("Drive ID", item.id))
        return out
    }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: "Details · Google Drive", title: item.name)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                HStack(spacing: 10) {
                    if item.previewKind != .none { pill("Preview", "eye") { later { ui.previewItem = item } } }
                    pill("Share", "link") { later { ui.shareTarget = item } }
                    if item.downloadable { pill("Download", "arrow.down.circle") { later { ui.download(item) } } }
                    if let l = details?.webViewLink {
                        pill("Copy Link", "doc.on.doc") {
                            UIPasteboard.general.string = l
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))

                if loading && details == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if let errorText {
                    Text(errorText).font(.system(size: 13)).foregroundColor(LibraryTheme.danger)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.0.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1.4)
                            .foregroundColor(LibraryTheme.secondary)
                        Text(row.1)
                            .font(.system(size: 14, design: ["MD5", "Drive ID"].contains(row.0) ? .monospaced : .default))
                            .foregroundColor(.white)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24))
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
                }
            }
            .task {
                do {
                    let d = try await GoogleDriveAPI.details(item.id)
                    details = d
                    loading = false
                    location = await GoogleDriveAPI.path(ofParents: d.parents)
                } catch {
                    loading = false
                    errorText = error.localizedDescription
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    /// Runs `body` once this sheet is gone (a sheet can't open another sheet while it is still on screen).
    private func later(_ body: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: body)
    }

    private func pill(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}