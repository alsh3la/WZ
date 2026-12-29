//
//  Actions.swift
//  Floating Thunder-menu actions for the Library file manager, plus Cloud view.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Actions

enum LibraryAction: String, CaseIterable, Identifiable {
    case newFolder, newFile, importFiles, mountFolder, cloud, wifi, drop, terminal, thunder, adm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newFolder:   return "New Folder"
        case .newFile:     return "New Text File"
        case .importFiles: return "Import Files"
        case .mountFolder: return "Mount Folder"
        case .cloud:       return "Cloud"
        case .wifi:        return "Wi-Fi Transfer"
        case .drop:        return "Mac Drop"
        case .terminal:    return "Terminal"
        case .thunder:     return "Thunder"
        case .adm:         return "ADM"
        }
    }

    var icon: String {
        switch self {
        case .newFolder:   return "folder.badge.plus"
        case .newFile:     return "doc.badge.plus"
        case .importFiles: return "square.and.arrow.down"
        case .mountFolder: return "externaldrive.badge.plus"
        case .cloud:       return "icloud"
        case .wifi:        return "wifi"
        case .drop:        return "macbook.and.iphone"
        case .terminal:    return "terminal"
        case .thunder:     return "bolt.fill"
        case .adm:         return "arrow.down.circle"
        }
    }

    var tint: Color {
        switch self {
        case .newFolder:   return .blue
        case .newFile:     return .teal
        case .importFiles: return .orange
        case .mountFolder: return .mint
        case .cloud:       return .cyan
        case .wifi:        return .purple
        case .drop:        return .pink
        case .terminal:    return .green
        case .thunder:     return .yellow
        case .adm:         return .indigo
        }
    }
}

// MARK: - File helpers

enum LibraryFileOps {
    /// Copies (coordinated, iCloud-safe) into `dir`. Returns first error message, if any.
    nonisolated static func importItems(_ urls: [URL], into dir: URL) -> String? {
        importItemsReporting(urls, into: dir).error
    }

    /// Same as `importItems`, also returning where each item landed (for Thunder's On Import rules).
    nonisolated static func importItemsReporting(_ urls: [URL], into dir: URL) -> (error: String?, imported: [URL]) {
        let fm = FileManager.default
        var firstError: String?
        var imported: [URL] = []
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
            if let e = coordError ?? copyError {
                if firstError == nil { firstError = e.localizedDescription }
            } else {
                imported.append(dest)
            }
        }
        return (firstError, imported)
    }

    @discardableResult
    nonisolated static func createTextFile(named raw: String, in dir: URL) throws -> URL? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let dest = LibraryStore.uniqueURL(dir.appendingPathComponent(name))
        guard FileManager.default.createFile(atPath: dest.path, contents: Data()) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return dest
    }
}

// MARK: - Shared download engine

private struct DownloadEngineKey: EnvironmentKey {
    static let defaultValue: MultipartDownloadEngine? = nil
}

extension EnvironmentValues {
    /// The app-wide download engine (owned by MainTab), so ADM opened from the
    /// Library shows the same downloads as the Menu and the Browser.
    var downloadEngine: MultipartDownloadEngine? {
        get { self[DownloadEngineKey.self] }
        set { self[DownloadEngineKey.self] = newValue }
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
    var cloud = false
    var onCloudImport: () -> Void = {}

    @Environment(\.downloadEngine) private var downloadEngine
    @State private var showADM = false
    @State private var open = false
    @State private var showImporter = false
    @State private var showMountPicker = false
    @State private var showCloud = false
    @State private var showWiFi = false
    @State private var showDrop = false
    @State private var showNewFile = false
    @State private var newFileName = "Untitled.txt"
    @State private var errorText: String?
    @State private var thunderLaunch: ThunderLaunch?

    /// "Mount Folder" is offered at the Library root and in Documents/Mount.
    private var actions: [LibraryAction] {
        if cloud { return [.newFolder, .importFiles] }
        let atRoot = directory.standardizedFileURL.path == LibraryStore.documents.standardizedFileURL.path
        let atList = LibraryMounts.isListFolder(directory)
        return LibraryAction.allCases.filter {
            switch $0 {
            case .mountFolder: return atRoot || atList
            case .adm:         return downloadEngine != nil
            default:           return true
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    // Full-screen dim: outside the menu's padding, so it reaches every edge.
                    if open && !hidden {
                        Color.black.opacity(0.4)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(.spring(duration: 0.3)) { open = false } }
                            .transition(.opacity)
                    }
                    if !hidden {
                        LibraryThunderMenu(open: $open,
                                           actions: actions,
                                           perform: perform)
                            .padding(.trailing, 20)
                            .padding(.bottom, 16 + bottomInset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.28), value: hidden)
                .animation(.spring(duration: 0.3), value: open)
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
                    let r = await Task.detached { LibraryFileOps.importItemsReporting(urls, into: dir) }.value
                    errorText = r.error
                    if !r.imported.isEmpty { ThunderEventBus.shared.post(.imported(r.imported, into: dir)) }
                    reload()
                }
            }
            // Mount Folder: pick a folder in the Files app and keep a bookmark to it. Nothing is copied.
            // (Own importer on a background view: two .fileImporter modifiers on one view clash in SwiftUI.)
            .background {
                Color.clear.fileImporter(isPresented: $showMountPicker,
                                         allowedContentTypes: [.folder],
                                         allowsMultipleSelection: true) { result in
                    guard case .success(let urls) = result else { return }
                    Task {
                        let err = await Task.detached { LibraryMounts.shared.add(urls) }.value
                        if let err { errorText = err }
                        else { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                        ThunderEventBus.shared.post(.mounted(LibraryMounts.shared.mountedURLs()))
                        reload()
                    }
                }
            }
            .sheet(isPresented: $showCloud, onDismiss: reload) {
                LibraryCloudView(directory: directory, onChange: reload)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showWiFi, onDismiss: reload) {
                LibraryWiFiView()
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showDrop, onDismiss: reload) {
                LibraryDropView()
                    .presentationDetents([.large])
            }
            // Files land in Documents/Downloads; reload in case that folder is the one on screen.
            .sheet(isPresented: $showADM, onDismiss: reload) {
                if let downloadEngine {
                    DownloadManagerView(engine: downloadEngine)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        .preferredColorScheme(.dark)
                }
            }
            .sheet(item: $thunderLaunch, onDismiss: reload) { launch in
                ThunderHomeView(launch: launch)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .alert("New Text File", isPresented: $showNewFile) {
                TextField("Name", text: $newFileName)
                Button("Create") {
                    do {
                        if let made = try LibraryFileOps.createTextFile(named: newFileName, in: directory) {
                            ThunderEventBus.shared.post(.created([made]))
                        }
                        reload()
                    }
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
        case .importFiles: if cloud { onCloudImport() } else { showImporter = true }
        case .mountFolder: showMountPicker = true
        case .cloud:       showCloud = true
        case .wifi:        showWiFi = true
        case .drop:        showDrop = true
        case .terminal:    onTerminal()
        case .thunder:
            // The menu is already animating closed; present once it's gone (no double animation).
            let dir = directory
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))
                thunderLaunch = ThunderLaunch(folder: dir)
            }
        case .adm:
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))   // same reason as .thunder
                showADM = true
            }
        }
    }
}

extension View {
    func libraryActions(directory: URL,
                        bottomInset: CGFloat = 0,
                        hidden: Bool = false,
                        onNewFolder: @escaping () -> Void,
                        onTerminal: @escaping () -> Void,
                        reload: @escaping () -> Void,
                        cloud: Bool = false,
                        onCloudImport: @escaping () -> Void = {}) -> some View {
        modifier(LibraryActionsModifier(directory: directory,
                                        bottomInset: bottomInset,
                                        hidden: hidden,
                                        onNewFolder: onNewFolder,
                                        onTerminal: onTerminal,
                                        reload: reload,
                                        cloud: cloud,
                                        onCloudImport: onCloudImport))
    }
}

// Floating button + grid: see LibraryThunderMenu.swift.

// MARK: - Wi-Fi transfer view

/// Start / Stop switch for the Wi-Fi file server (WiFiServer.swift).
struct LibraryWiFiView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var wifi = WiFiServer.shared
    @State private var copiedURL = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LibraryHeader(eyebrow: "Library · Wi-Fi", title: "Wi-Fi Transfer")
                        .padding(.bottom, 10)

                    LibrarySectionLabel("Server")
                    card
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
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                LibraryIconTile(symbol: "wifi", side: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Wi-Fi Server").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                    Text(wifi.isRunning ? "Running" : "Off")
                        .font(.system(size: 14)).foregroundColor(LibraryTheme.secondary)
                }
                Spacer()
                Toggle("Wi-Fi Server", isOn: Binding(get: { wifi.isRunning },
                                                     set: { wifi.setRunning($0) }))
                    .labelsHidden()
                    .tint(LibraryTheme.accent)
            }
            .padding(16)

            if wifi.isRunning {
                Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 70)
                HStack(spacing: 10) {
                    if let url = wifi.urlString {
                        Text(url)
                            .font(.system(size: 15, weight: .medium, design: .monospaced))
                            .foregroundColor(LibraryTheme.accent)
                            .textSelection(.enabled)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = url
                            copiedURL = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copiedURL = false }
                        } label: {
                            Image(systemName: copiedURL ? "checkmark" : "doc.on.doc")
                                .foregroundColor(copiedURL ? .green : LibraryTheme.secondary)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Connect to Wi-Fi to get an address")
                            .font(.system(size: 14)).foregroundColor(LibraryTheme.secondary)
                        Spacer()
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                Text("Open this address in a browser on the same network. Keep the app open while transferring.")
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 14)
            }

            if let err = wifi.lastError {
                Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 70)
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .libraryCard()
        .animation(.smooth(duration: 0.25), value: wifi.isRunning)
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
