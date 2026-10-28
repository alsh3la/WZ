//
//  SettingsView.swift
//  Menu tab: app settings — profile picture and custom background image.
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var settingsStore: AppSettingsStore
    @Environment(\.menuTokens) private var tokens

    @State private var profilePickerItem: PhotosPickerItem?
    @State private var backgroundPickerItem: PhotosPickerItem?
    @State private var nameDraft: String = ""
    @ObservedObject private var sync = DriveSyncEngine.shared
    /// Read by the File Manager (FileManager.swift) through the same key.
    @AppStorage("settings.showBackgroundOnFileManager") private var showBackgroundOnFileManager = true
    @ObservedObject private var accentManager = AccentThemeManager.shared
    private let titleBar = TitleBarSettings.shared  // Title Bar customiser (TitleBarCustomiserView.swift)
    private let trakt = TraktAuthManager.shared     // Trakt row (TraktSettingsView.swift)

    var body: some View {
        scrollContent
            .menuScreenBackground(image: nil)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .modifier(PickerChangeHandlers(
                profilePickerItem: $profilePickerItem,
                backgroundPickerItem: $backgroundPickerItem,
                settingsStore: settingsStore,
                loadImage: loadImage
            ))
            .onAppear { nameDraft = settingsStore.userName }
            .onChange(of: settingsStore.userName) { _, new in nameDraft = new }
            .task {
                await trakt.restoreSession()
                await sync.autoSyncIfDue()
            }
            .onDisappear(perform: commitNameDraft)
    }

    private var scrollContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                profileSection
                backgroundSection
                interfaceSection
                accentSection
                traktSection
                transferSection
                driveSyncSection
                updateSection
                versionFooter
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Header

    /// Matches MenuView's eyebrow-gradient + heavy rounded title theme so
    /// Settings reads as the same screen family rather than a system page.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("PROFILE · APPEARANCE")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(
                    LinearGradient(
                        colors: tokens.colors.eyebrowGradient,
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            Text("Settings")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    // MARK: Profile Section

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Profile").menuSectionHeaderStyle()

            MenuGroupedSection(showsBackground: false) {
                profileHeader

                MenuRowDivider()

                autoSyncRow
            }
        }
    }

    /// Centered hero: ringed avatar with a camera badge and a big editable name.
    private var profileHeader: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                profileAvatar

                PhotosPicker(selection: $profilePickerItem, matching: .images) {
                    Image(systemName: settingsStore.profileImage == nil ? "plus" : "camera.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(tokens.colors.accent))
                        .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 3))
                }
                .offset(x: 2, y: 2)
            }

            VStack(spacing: 4) {
                TextField(
                    "",
                    text: $nameDraft,
                    prompt: Text("Your Name").foregroundColor(tokens.colors.textSecondary)
                )
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
                .multilineTextAlignment(.center)
                .textContentType(.name)
                .submitLabel(.done)
                .onSubmit(commitNameDraft)

                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Tap your name to edit")
                        .font(tokens.typography.subtitle)
                }
                .foregroundColor(tokens.colors.textSecondary)
            }

            if settingsStore.profileImage != nil {
                Button(role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.2)) { settingsStore.clearProfileImage() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "trash")
                        Text("Remove Photo")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(tokens.colors.destructive)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(tokens.colors.destructive.opacity(0.15)))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.bottom, 18)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private var autoSyncRow: some View {
        HStack(spacing: 12) {
            Image(systemName: sync.busy ? "arrow.triangle.2.circlepath" : "icloud")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.accent)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text("Auto Sync · 24 Hours")
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(sync.autoSummary)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(sync.autoFailed ? tokens.colors.destructive : tokens.colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(get: { sync.autoSyncEnabled },
                                     set: { sync.setAutoSync($0) }))
                .labelsHidden()
                .tint(tokens.colors.accent)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private func commitNameDraft() {
        settingsStore.setUserName(nameDraft)
    }

    private var profileAvatar: some View {
        let ring = tokens.colors.eyebrowGradient
        let ringColors: [Color] = ring.isEmpty
            ? [tokens.colors.accent, tokens.colors.accent]
            : ring + [ring[0]]

        return Group {
            if let image = settingsStore.profileImage {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
            } else {
                ZStack {
                    Circle().fill(tokens.colors.accents.neutral.background)
                    Image(systemName: "person.fill")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundColor(tokens.colors.accents.neutral.foreground)
                }
            }
        }
        .frame(width: 92, height: 92)
        .clipShape(Circle())
        .contentShape(Circle())
        .padding(4)
        .background(
            Circle().strokeBorder(AngularGradient(colors: ringColors, center: .center), lineWidth: 2.5)
        )
    }

    // MARK: Background Section

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Appearance").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    backgroundPreview

                    HStack {
                        PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                            Text("Choose Background")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.accent)
                        }

                        Spacer()

                        if settingsStore.backgroundImage != nil {
                            Button("Reset", role: .destructive) {
                                settingsStore.clearBackgroundImage()
                            }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                        }
                    }

                    if settingsStore.backgroundImage != nil {
                        Divider().background(tokens.colors.divider)

                        Toggle(isOn: Binding(
                            get: { settingsStore.showBackgroundOnGameHub },
                            set: { settingsStore.setShowBackgroundOnGameHub($0) }
                        )) {
                            Text("Show on Game Hub")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textPrimary)
                        }
                        .tint(tokens.colors.accent)

                        Divider().background(tokens.colors.divider)

                        Toggle(isOn: $showBackgroundOnFileManager) {
                            Text("Show on File Manager")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textPrimary)
                        }
                        .tint(tokens.colors.accent)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private var backgroundPreview: some View {
        Group {
            if let backgroundImage = settingsStore.backgroundImage {
                // Photo as a non-interactive overlay: a scaledToFill image is far
                // bigger than its 140pt frame, and the overflow stays tappable
                // after clipping — it was sitting on top of the Profile section.
                Color.clear
                    .overlay {
                        Image(uiImage: backgroundImage)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
            } else {
                ZStack {
                    tokens.colors.background
                    Text("No custom background")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
        }
        .frame(height: 140)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous))
    }

    // MARK: Interface Section

    private var interfaceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Interface").menuSectionHeaderStyle()

            MenuGroupedSection {
                NavigationLink {
                    TitleBarCustomiserView()
                } label: {
                    SettingsRow(icon: "rectangle.topthird.inset.filled", title: "Title Bar & Layout",
                                subtitle: titleBar.config.style.title)
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: Accent Theme Section

    private var accentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Theme").menuSectionHeaderStyle()

            MenuGroupedSection {
                NavigationLink {
                    AccentThemeView()
                } label: {
                    SettingsRow(icon: "paintpalette.fill", title: "Accent Theme",
                                subtitle: accentManager.current.name)
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: Trakt Section

    private var traktSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Trakt").menuSectionHeaderStyle()

            MenuGroupedSection {
                NavigationLink {
                    TraktSettingsView()
                } label: {
                    SettingsRow(icon: "arrow.triangle.2.circlepath", title: "Trakt",
                                subtitle: traktSubtitle)
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    private var traktSubtitle: String {
        guard trakt.isConnected else { return "Sync, watchlist & scrobbling" }
        return trakt.user.map { "Connected · @\($0.username)" } ?? "Connected"
    }

    // MARK: Import & Export Section

    private var transferSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Backup").menuSectionHeaderStyle()

            MenuGroupedSection {
                NavigationLink {
                    SettingsTransferView(settingsStore: settingsStore) {
                        nameDraft = settingsStore.userName
                    }
                } label: {
                    SettingsRow(icon: "arrow.up.arrow.down", title: "Import & Export",
                                subtitle: "Back up or restore your settings")
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: Google Drive Sync Section

    private var driveSyncSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cloud").menuSectionHeaderStyle()

            MenuGroupedSection {
                NavigationLink {
                    DriveSyncView(settingsStore: settingsStore) {
                        nameDraft = settingsStore.userName
                    }
                } label: {
                    SettingsRow(icon: "icloud.and.arrow.up", title: "Google Drive Sync",
                                subtitle: "Bookmarks, history, profile & background")
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: Updates Section

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Updates").menuSectionHeaderStyle()

            MenuGroupedSection {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    // force: bypasses the once-per-session guard and "Skip this version".
                    AppUpdateChecker.shared.check(force: true)
                } label: {
                    SettingsRow(icon: "arrow.down.circle", title: "Check for Updates",
                                subtitle: appVersionText)
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: App Version

    /// Reads the version and build number from the app's Info.plist.
    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "Version \(version) (\(build))"
    }

    private var appDisplayName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? "App"
    }

    private var versionFooter: some View {
        VStack(spacing: 3) {
            Text(appDisplayName)
                .font(tokens.typography.subtitle.weight(.semibold))
            Text(appVersionText)
                .font(tokens.typography.subtitle)
        }
        .foregroundColor(tokens.colors.textSecondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    // MARK: Helpers

    private func loadImage(from item: PhotosPickerItem?, apply: @escaping (UIImage) -> Void) {
        guard let item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data) {
                await MainActor.run { apply(uiImage) }
            }
        }
    }
}

// MARK: - Extracted Modifiers
//
// Pulled out of `body` so the compiler type-checks each piece on its own
// instead of one giant chained expression — that single expression was
// what made `body` time out ("unable to type-check this expression in
// reasonable time"). Splitting it into named ViewModifiers/functions with
// explicit types gives the compiler far smaller problems to solve.

private struct ProfileCropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
    /// false = profile photo (circle), true = Menu background (screen-shaped window).
    var isBackground = false
}

/// Wires the two PhotosPicker selections to their store setters. Both a new profile
/// photo and a new background go through the crop screen first.
private struct PickerChangeHandlers: ViewModifier {
    @Binding var profilePickerItem: PhotosPickerItem?
    @Binding var backgroundPickerItem: PhotosPickerItem?
    let settingsStore: AppSettingsStore
    let loadImage: (PhotosPickerItem?, @escaping (UIImage) -> Void) -> Void

    @State private var cropRequest: ProfileCropRequest?

    func body(content: Content) -> some View {
        content
            .onChange(of: profilePickerItem) { _, newItem in
                guard newItem != nil else { return }
                loadImage(newItem) { cropRequest = ProfileCropRequest(image: $0) }
                // Reset so picking the same photo again still triggers a change.
                profilePickerItem = nil
            }
            .onChange(of: backgroundPickerItem) { _, newItem in
                guard newItem != nil else { return }
                loadImage(newItem) { cropRequest = ProfileCropRequest(image: $0, isBackground: true) }
                backgroundPickerItem = nil
            }
            .fullScreenCover(item: $cropRequest) { request in
                let screen = UIScreen.main.bounds.size
                ProfileImageCropView(
                    image: request.image,
                    aspect: request.isBackground ? screen.width / max(screen.height, 1) : 1,
                    circular: !request.isBackground,
                    onCancel: { cropRequest = nil },
                    onDone: { cropped in
                        if request.isBackground {
                            settingsStore.setBackgroundImage(cropped)
                        } else {
                            settingsStore.setProfileImage(cropped)
                        }
                        cropRequest = nil
                    }
                )
            }
    }
}

/// The "Import from URL" prompt and the "Import Failed" error alert.
private struct ImportAlerts: ViewModifier {
    @Binding var showImportURLPrompt: Bool
    @Binding var importURLString: String
    @Binding var showImportError: Bool
    @Binding var importErrorMessage: String?
    let onImportFromURL: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Import from URL", isPresented: $showImportURLPrompt) {
                TextField("https://example.com/settings.json", text: $importURLString)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Import", action: onImportFromURL)
            } message: {
                Text("Paste a link to a settings JSON file.")
            }
            .alert("Import Failed", isPresented: $showImportError) {
                Button("OK") { importErrorMessage = nil }
            } message: {
                Text(importErrorMessage ?? "")
            }
    }
}


// MARK: - Shared Row

struct SettingsRow: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(tokens.colors.accents.blue.background)
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(tokens.colors.accents.blue.foreground)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

// MARK: - Import & Export Screen

struct SettingsTransferView: View {
    @ObservedObject var settingsStore: AppSettingsStore
    var onChanged: () -> Void = {}
    @Environment(\.menuTokens) private var tokens

    @State private var showImportURLPrompt = false
    @State private var importURLString = ""
    @State private var showFileImporter = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var exportedFile: ExportedFile?
    @State private var savedMessage: String?
    @State private var showSaved = false
    @State private var importsEverything = false
    @State private var showRestartNotice = false

    struct ExportedFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("BACKUP · RESTORE")
                        .font(tokens.typography.eyebrow)
                        .tracking(tokens.typography.eyebrowTracking)
                        .foregroundStyle(
                            LinearGradient(colors: tokens.colors.eyebrowGradient,
                                           startPoint: .leading, endPoint: .trailing)
                        )
                    Text("Import & Export")
                        .font(tokens.typography.largeTitle)
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .padding(.top, 4)

                optionsSection

                if isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Working…")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json, .zip],
                      onCompletion: handleFileImportResult)
        .sheet(item: $exportedFile) { file in
            SettingsExportShareSheet(items: [file.url])
        }
        .modifier(ImportAlerts(
            showImportURLPrompt: $showImportURLPrompt,
            importURLString: $importURLString,
            showImportError: $showError,
            importErrorMessage: $errorMessage,
            onImportFromURL: importFromURLTapped
        ))
        .alert("Saved", isPresented: $showSaved) {
            Button("OK") { savedMessage = nil }
        } message: {
            Text(savedMessage ?? "")
        }
        .alert("Restore Complete", isPresented: $showRestartNotice) {
            Button("OK") {}
        } message: {
            Text("Everything was restored. Close and reopen the app to load all restored data.")
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Options").menuSectionHeaderStyle()

            MenuGroupedSection {
                Button {
                    importURLString = ""
                    showImportURLPrompt = true
                } label: {
                    SettingsRow(icon: "link", title: "Import from URL",
                                subtitle: "Restore from a hosted settings.json")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button {
                    importsEverything = false
                    showFileImporter = true
                } label: {
                    SettingsRow(icon: "doc.badge.arrow.up", title: "Import from File",
                                subtitle: "Pick a .zip or settings.json from Files")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button(action: exportTapped) {
                    SettingsRow(icon: "square.and.arrow.up", title: "Export Settings",
                                subtitle: "Zip with settings, profile & background")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button(action: saveToFileManagerTapped) {
                    SettingsRow(icon: "folder.badge.plus", title: "Save to File Manager",
                                subtitle: "Store the zip inside the app")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button(action: fullExportTapped) {
                    SettingsRow(icon: "externaldrive.fill.badge.checkmark", title: "Full App Backup",
                                subtitle: "Everything: data, history, bookmarks & settings")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button {
                    importsEverything = true
                    showFileImporter = true
                } label: {
                    SettingsRow(icon: "arrow.triangle.2.circlepath.circle", title: "Import Everything",
                                subtitle: "Restore a full app backup zip")
                }
                .buttonStyle(PressableRowStyle())
            }
            .disabled(isWorking)
        }
    }

    private func handleFileImportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            if importsEverything {
                run(restartAfter: true) {
                    try await FullBackup.restore(from: url)
                    await MainActor.run { settingsStore.reloadFromDisk() }
                }
            } else if url.pathExtension.lowercased() == "zip" {
                run { try await settingsStore.importSettingsArchive(from: url) }
            } else {
                run { try await settingsStore.importSettings(fromLocalFile: url) }
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func importFromURLTapped() {
        run { try await settingsStore.importSettings(fromRemoteJSON: importURLString) }
    }

    private func exportTapped() {
        isWorking = true
        Task {
            do {
                let url = try await settingsStore.exportSettingsArchive()
                exportedFile = ExportedFile(url: url)
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isWorking = false
        }
    }

    private func saveToFileManagerTapped() {
        isWorking = true
        Task {
            do {
                let zip = try await settingsStore.exportSettingsArchive()
                let dest = try settingsStore.saveBackupToFileManager(zip)
                savedMessage = "Saved \(dest.lastPathComponent) to Settings Backups."
                showSaved = true
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isWorking = false
        }
    }

    private func fullExportTapped() {
        isWorking = true
        Task {
            do {
                exportedFile = ExportedFile(url: try await FullBackup.export())
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isWorking = false
        }
    }

    private func run(restartAfter: Bool = false, _ operation: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            do {
                try await operation()
                onChanged()
                if restartAfter { showRestartNotice = true }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isWorking = false
        }
    }
}

// MARK: - Share Sheet

private struct SettingsExportShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
