//
//  Actions.swift
//  Floating "+" actions for the Library file manager, plus Cloud view.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Actions

enum LibraryAction: String, CaseIterable, Identifiable {
    case newFolder, newFile, importFiles, cloud, terminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newFolder:   return "New Folder"
        case .newFile:     return "New Text File"
        case .importFiles: return "Import Files"
        case .cloud:       return "Cloud"
        case .terminal:    return "Terminal"
        }
    }

    var icon: String {
        switch self {
        case .newFolder:   return "folder.badge.plus"
        case .newFile:     return "doc.badge.plus"
        case .importFiles: return "square.and.arrow.down"
        case .cloud:       return "icloud"
        case .terminal:    return "terminal"
        }
    }

    var tint: Color {
        switch self {
        case .newFolder:   return .blue
        case .newFile:     return .teal
        case .importFiles: return .orange
        case .cloud:       return .cyan
        case .terminal:    return .green
        }
    }
}

// MARK: - File helpers

enum LibraryFileOps {
    /// Copies (coordinated, iCloud-safe) into `dir`. Returns first error message, if any.
    nonisolated static func importItems(_ urls: [URL], into dir: URL) -> String? {
        let fm = FileManager.default
        var firstError: String?
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let dest = LibraryStore.uniqueURL(dir.appendingPathComponent(src.lastPathComponent, isDirectory: isDir))
            var coordError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { readURL in
                do { try fm.copyItem(at: readURL, to: dest) } catch { copyError = error }
            }
            if firstError == nil, let e = coordError ?? copyError { firstError = e.localizedDescription }
        }
        return firstError
    }

    nonisolated static func createTextFile(named raw: String, in dir: URL) throws {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        let dest = LibraryStore.uniqueURL(dir.appendingPathComponent(name))
        guard FileManager.default.createFile(atPath: dest.path, contents: Data()) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

// MARK: - Modifier

private struct LibraryActionsModifier: ViewModifier {
    let directory: URL
    let bottomInset: CGFloat
    let hidden: Bool
    let onNewFolder: () -> Void
    let onTerminal: () -> Void
    let reload: () -> Void

    @State private var open = false
    @State private var showImporter = false
    @State private var showCloud = false
    @State private var showNewFile = false
    @State private var newFileName = "Untitled.txt"
    @State private var errorText: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if !hidden {
                        LibraryActionsFAB(open: $open, perform: perform)
                            .padding(.trailing, 20)
                            .padding(.bottom, 16 + bottomInset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.28), value: hidden)
            }
            .onChange(of: hidden) { _, isHidden in
                if isHidden { open = false }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                let dir = directory
                Task {
                    let err = await Task.detached { LibraryFileOps.importItems(urls, into: dir) }.value
                    errorText = err
                    reload()
                }
            }
            .sheet(isPresented: $showCloud, onDismiss: reload) {
                LibraryCloudView(directory: directory, onChange: reload)
                    .presentationDetents([.medium, .large])
            }
            .alert("New Text File", isPresented: $showNewFile) {
                TextField("Name", text: $newFileName)
                Button("Create") {
                    do { try LibraryFileOps.createTextFile(named: newFileName, in: directory); reload() }
                    catch { errorText = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Error", isPresented: Binding(get: { errorText != nil },
                                                 set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
    }

    private func perform(_ a: LibraryAction) {
        switch a {
        case .newFolder:   onNewFolder()
        case .newFile:     newFileName = "Untitled.txt"; showNewFile = true
        case .importFiles: showImporter = true
        case .cloud:       showCloud = true
        case .terminal:    onTerminal()
        }
    }
}

extension View {
    func libraryActions(directory: URL,
                        bottomInset: CGFloat = 0,
                        hidden: Bool = false,
                        onNewFolder: @escaping () -> Void,
                        onTerminal: @escaping () -> Void,
                        reload: @escaping () -> Void) -> some View {
        modifier(LibraryActionsModifier(directory: directory,
                                        bottomInset: bottomInset,
                                        hidden: hidden,
                                        onNewFolder: onNewFolder,
                                        onTerminal: onTerminal,
                                        reload: reload))
    }
}

// MARK: - Floating button

struct LibraryActionsFAB: View {
    @Binding var open: Bool
    let perform: (LibraryAction) -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if open {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(duration: 0.3)) { open = false } }
                    .transition(.opacity)
            }

            VStack(alignment: .trailing, spacing: 14) {
                if open {
                    ForEach(Array(LibraryAction.allCases.reversed().enumerated()), id: \.element.id) { idx, a in
                        Button {
                            withAnimation(.spring(duration: 0.3)) { open = false }
                            perform(a)
                        } label: {
                            HStack(spacing: 12) {
                                Text(a.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 16).padding(.vertical, 10)
                                    .background(Capsule().fill(LibraryTheme.bar))
                                    .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
                                LibraryIconTile(symbol: a.icon, side: 46)
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(LibraryTheme.accent.opacity(0.35), lineWidth: 1))
                            }
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.6, anchor: .bottomTrailing)))
                        .animation(.spring(duration: 0.35).delay(Double(idx) * 0.03), value: open)
                    }
                }

                Button {
                    withAnimation(.spring(duration: 0.3)) { open.toggle() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundColor(.white)
                        .rotationEffect(.degrees(open ? 45 : 0))
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(LibraryTheme.fab))
                        .shadow(color: LibraryTheme.fab.opacity(0.55), radius: 16, y: 4)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .ignoresSafeArea()
    }
}

// MARK: - Cloud view

struct LibraryCloudView: View {
    let directory: URL
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var downloading = false
    @State private var showImporter = false
    @State private var message: String?
    @State private var isError = false

    private var urlValid: Bool {
        URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.hasPrefix("http") == true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LibraryHeader(eyebrow: "Library · Cloud", title: "Cloud")
                        .padding(.bottom, 10)

                    LibrarySectionLabel("Cloud Storage")
                    VStack(spacing: 0) {
                        NavigationLink {
                            LibraryDriveView(directory: directory, onChange: onChange)
                        } label: {
                            row("externaldrive.fill.badge.icloud", "Google Drive", "Sign in, browse, download and upload")
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 70)

                        Button { showImporter = true } label: {
                            row("icloud.and.arrow.down", "iCloud Drive & Files", "Import from iCloud, Dropbox, OneDrive…")
                        }
                        .buttonStyle(.plain)
                    }
                    .libraryCard()

                    LibrarySectionLabel("Download from URL").padding(.top, 14)
                    VStack(alignment: .leading, spacing: 14) {
                        TextField("", text: $urlText, prompt: Text("https://example.com/file.zip").foregroundColor(LibraryTheme.secondary))
                            .foregroundColor(.white)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit(download)
                        Divider().overlay(Color.white.opacity(0.08))
                        Button(action: download) {
                            HStack {
                                if downloading { ProgressView().tint(LibraryTheme.accent).padding(.trailing, 4) }
                                Text(downloading ? "Downloading…" : "Download to \(directory.lastPathComponent)")
                                Spacer()
                            }
                            .foregroundColor(LibraryTheme.accent)
                        }
                        .disabled(downloading || !urlValid)
                        .opacity(urlValid || downloading ? 1 : 0.4)
                    }
                    .padding(18)
                    .libraryCard()

                    if let message {
                        Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(isError ? LibraryTheme.danger : LibraryTheme.accentSoft)
                            .padding(.horizontal, 4).padding(.top, 6)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                let dir = directory
                downloading = true
                Task {
                    let err = await Task.detached { LibraryFileOps.importItems(urls, into: dir) }.value
                    downloading = false
                    finish(error: err, ok: "Imported \(urls.count) item\(urls.count == 1 ? "" : "s").")
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func row(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 14) {
            LibraryIconTile(symbol: icon, side: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                Text(sub).font(.system(size: 14)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
        }
        .padding(16)
        .contentShape(Rectangle())
    }

    private func download() {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !downloading, let remote = URL(string: raw), remote.scheme?.hasPrefix("http") == true else { return }
        downloading = true
        message = nil
        let dir = directory
        Task {
            do {
                let (tmp, resp) = try await URLSession.shared.download(from: remote)
                let suggested = resp.suggestedFilename ?? remote.lastPathComponent
                let name = suggested.isEmpty ? "download" : suggested
                let dest = LibraryStore.uniqueURL(dir.appendingPathComponent(name))
                try FileManager.default.moveItem(at: tmp, to: dest)
                downloading = false
                urlText = ""
                finish(error: nil, ok: "Saved \(dest.lastPathComponent)")
            } catch {
                downloading = false
                finish(error: error.localizedDescription, ok: "")
            }
        }
    }

    private func finish(error: String?, ok: String) {
        if let error { message = error; isError = true }
        else { message = ok; isError = false }
        onChange()
        NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
    }
}
