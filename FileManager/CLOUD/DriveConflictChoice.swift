//
//  DriveConflictChoice.swift
//  Grim
//
//  Created by rs on 03/11/2026.
//


//
//  DriveConflictSheet.swift
//  Grim
//
//  Upload conflicts for Google Drive: when a file with the same name is already in the destination folder,
//  the user chooses per file: Replace (overwrite the Drive file's content, same file id), Keep Both
//  (uploads as "name (1).ext"), Rename (own name) or Skip.
//  Also holds the two Drive API calls this needs: replace(...) and uniqueName(...).
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

enum DriveConflictChoice: String, CaseIterable, Identifiable {
    case replace = "Replace", keepBoth = "Keep Both", rename = "Rename", skip = "Skip"
    var id: String { rawValue }
}

struct DriveConflictItem: Identifiable {
    let url: URL
    /// The file already on Drive.
    let existingID: String
    var choice: DriveConflictChoice = .keepBoth
    var newName: String
    var id: URL { url }
}

struct DriveUploadConflict: Identifiable {
    let id = UUID()
    let urls: [URL]
    let scoped: Bool
    let parent: String
    let items: [DriveConflictItem]
}

/// What to do with one file of an upload.
enum DriveUploadPlan {
    case replace(String)      // existing Drive file id
    case keepBoth
    case rename(String)
    case skip
}

// MARK: - API

extension GoogleDriveAPI {
    /// "Report.pdf" -> "Report (1).pdf" (or (2), (3)… until the name is free in `parent`).
    static func uniqueName(_ name: String, in parent: String) async -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        for n in 1..<100 {
            let candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            if (try? await findChild(name: candidate, parent: parent, folder: false)) == nil { return candidate }
        }
        let tag = String(UUID().uuidString.prefix(6))
        return ext.isEmpty ? "\(base) \(tag)" : "\(base) \(tag).\(ext)"
    }

    /// Overwrites the CONTENT of an existing Drive file (same id, same name, same sharing, new version).
    static func replace(_ url: URL, fileID: String,
                        bytes: (@Sendable (Int64) -> Void)? = nil,
                        progress: @escaping @MainActor (String) -> Void) async throws {
        await progress(url.lastPathComponent)
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        // 1) start a resumable update session
        var start = try await request(URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(fileID)?uploadType=resumable&supportsAllDrives=true")!)
        start.httpMethod = "PATCH"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = Data("{}".utf8)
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

// MARK: - Sheet

struct DriveConflictSheet: View {
    let conflict: DriveUploadConflict
    let onContinue: ([DriveConflictItem]) -> Void
    let onCancel: () -> Void

    @State private var items: [DriveConflictItem]

    init(conflict: DriveUploadConflict,
         onContinue: @escaping ([DriveConflictItem]) -> Void,
         onCancel: @escaping () -> Void) {
        self.conflict = conflict
        self.onContinue = onContinue
        self.onCancel = onCancel
        _items = State(initialValue: conflict.items.map { item in
            var i = item
            i.newName = Self.suggest(item.url.lastPathComponent)
            return i
        })
    }

    private static func suggest(_ name: String) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        return ext.isEmpty ? "\(base) (1)" : "\(base) (1).\(ext)"
    }

    /// Rename needs a non-empty name that differs from the original and from the other renamed files.
    private func isValidRename(_ item: DriveConflictItem, others: inout Set<String>) -> Bool {
        let n = item.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !n.isEmpty && !n.contains("/")
            && n.caseInsensitiveCompare(item.url.lastPathComponent) != .orderedSame
            && others.insert(n.lowercased()).inserted
    }

    private var allValid: Bool {
        var seen = Set<String>()
        return items.filter { $0.choice == .rename }.allSatisfy { isValidRename($0, others: &seen) }
    }

    private var anythingToUpload: Bool { items.contains { $0.choice != .skip } }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: "Upload · Google Drive",
                              title: items.count == 1 ? "Already on Drive" : "\(items.count) Already on Drive")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))

                Text("A file with the same name is already in this folder. Replace overwrites the Drive file with the new content, Keep Both uploads it as a copy.")
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))

                if items.count > 1 {
                    HStack(spacing: 10) {
                        quick("Replace All", .replace)
                        quick("Keep Both All", .keepBoth)
                        quick("Skip All", .skip)
                        Spacer(minLength: 0)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
                }

                ForEach($items) { $item in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "doc")
                                .foregroundColor(LibraryTheme.accent)
                            Text(item.url.lastPathComponent)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                        }
                        Picker("", selection: $item.choice) {
                            ForEach(DriveConflictChoice.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if item.choice == .rename {
                            TextField("New name", text: $item.newName)
                                .font(.system(size: 14))
                                .foregroundColor(.white)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.interactively)
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel).foregroundColor(LibraryTheme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Upload") { onContinue(items) }
                        .fontWeight(.semibold)
                        .foregroundColor(LibraryTheme.accent)
                        .disabled(!allValid || !anythingToUpload)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func quick(_ title: String, _ choice: DriveConflictChoice) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            for i in items.indices { items[i].choice = choice }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}
