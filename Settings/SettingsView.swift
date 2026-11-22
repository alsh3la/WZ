//
//  SettingsView.swift
//  Menu tab: app settings.
//
//  Layout (top to bottom):
//    1. Profile         – avatar, name, live status chips (theme / Trakt / auto sync)
//    2. Appearance      – Accent Theme, Title Bar & Layout
//    3. Background      – custom wallpaper + where it shows
//    4. Connections     – Trakt, Google Drive Sync, API Manager, Auto Sync
//    5. Data            – Import & Export
//    6. About           – Check for Updates, version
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
    @State private var showProfilePicker = false
    @State private var showNameAlert = false
    /// Time of the last completed sync (set when the sync engine finishes without failing).
    @AppStorage("settings.lastAutoSyncAt") private var lastAutoSyncAt: Double = 0
    @ObservedObject private var sync = DriveSyncEngine.shared
    /// Read by the File Manager (FileManager.swift) through the same key.
    @AppStorage("settings.showBackgroundOnFileManager") private var showBackgroundOnFileManager = true
    @ObservedObject private var accentManager = AccentThemeManager.shared
    /// Read by MenuView through the same key.
    @AppStorage("settings.showBackgroundOnMenu") private var showBackgroundOnMenu = true
    private let titleBar = TitleBarSettings.shared  // Title Bar customiser (TitleBarCustomiserView.swift)
    private let trakt = TraktAuthManager.shared     // Trakt row (TraktSettingsView.swift)

    private var theme: AccentTheme { accentManager.current }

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
            .photosPicker(isPresented: $showProfilePicker, selection: $profilePickerItem, matching: .images)
            .alert("Edit Name", isPresented: $showNameAlert) {
                TextField("Your Name", text: $nameDraft)
                Button("Cancel", role: .cancel) { nameDraft = settingsStore.userName }
                Button("Save") { commitNameDraft() }
            }
            .onChange(of: sync.busy) { old, new in
                if old && !new && !sync.autoFailed { lastAutoSyncAt = Date().timeIntervalSince1970 }
            }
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
                appearanceSection
                backgroundSection
                connectionsSection
                dataSection
                aboutSection
                versionFooter
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Header

    /// Matches MenuView's eyebrow-gradient + heavy rounded title theme so
    /// Settings reads as the same screen family rather than a system page.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("PROFILE · PREFERENCES")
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

    /// Small icon + the shared section-header style, so every group is easy to spot while scrolling.
    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(theme.soft)
            Text(title).menuSectionHeaderStyle()
        }
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 1. Profile

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Profile", symbol: "person.crop.circle.fill")

            VStack(spacing: 0) {
                profileHeader
                statusChips
                    .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Centered hero: ringed avatar + name, with a single edit menu in the corner
    /// (Edit Image · Edit Name · Remove Photo). No card background.
    private var profileHeader: some View {
        VStack(spacing: 14) {
            profileAvatar

            Text(settingsStore.userName.isEmpty ? "Your Name" : settingsStore.userName)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundColor(settingsStore.userName.isEmpty ? tokens.colors.textSecondary
                                                                : tokens.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .overlay(alignment: .topTrailing) { editMenu.padding(6) }
    }

    /// The one edit icon: image, name and photo removal live here.
    private var editMenu: some View {
        Menu {
            Button { showProfilePicker = true } label: {
                Label("Edit Image", systemImage: "photo")
            }
            Button {
                nameDraft = settingsStore.userName
                showNameAlert = true
            } label: {
                Label("Edit Name", systemImage: "pencil")
            }
            if settingsStore.profileImage != nil {
                Button(role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.2)) { settingsStore.clearProfileImage() }
                } label: {
                    Label("Remove Photo", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "pencil")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(theme.soft)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tokens.colors.groupBackground))
                .overlay(Circle().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        }
        .accessibilityLabel("Edit profile")
    }

    /// Three at-a-glance chips so the state of theme / Trakt / sync is visible without opening anything.
    private var statusChips: some View {
        HStack(spacing: 8) {
            statusChip(icon: "paintpalette.fill", text: theme.name, on: true)
            statusChip(icon: "arrow.triangle.2.circlepath",
                       text: trakt.isConnected ? "Trakt On" : "Trakt Off",
                       on: trakt.isConnected)
            statusChip(icon: sync.busy ? "arrow.triangle.2.circlepath" : "icloud",
                       text: sync.autoSyncEnabled ? "Auto Sync" : "Sync Off",
                       on: sync.autoSyncEnabled)
        }
        .padding(.horizontal, 12)
    }

    private func statusChip(icon: String, text: String, on: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundColor(on ? theme.soft : tokens.colors.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(on ? theme.accent.opacity(0.16) : Color.white.opacity(0.06))
        )
        .overlay(
            Capsule().stroke(on ? theme.accent.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
        )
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

    // MARK: 2. Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Appearance", symbol: "paintbrush.pointed.fill")

            MenuGroupedSection {
                NavigationLink {
                    AccentThemeView()
                } label: {
                    SettingsRow(icon: "paintpalette.fill", title: "Accent Theme",
                                subtitle: "Icons, toggles & buttons",
                                value: theme.name)
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                NavigationLink {
                    TitleBarCustomiserView()
                } label: {
                    SettingsRow(icon: "rectangle.topthird.inset.filled", title: "Title Bar & Layout",
                                subtitle: "Header style and arrangement",
                                value: titleBar.config.style.title)
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    // MARK: 3. Background

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Background", symbol: "photo.fill")

            MenuGroupedSection {
                backgroundPreview
                    .padding(tokens.spacing.cardPadding)

                if settingsStore.backgroundImage != nil {
                    MenuRowDivider()

                    SettingsToggleRow(
                        icon: "gamecontroller.fill",
                        title: "Show on Game Hub",
                        subtitle: "Wallpaper behind the hub cards",
                        isOn: Binding(
                            get: { settingsStore.showBackgroundOnGameHub },
                            set: { settingsStore.setShowBackgroundOnGameHub($0) }
                        )
                    )

                    MenuRowDivider()

                    SettingsToggleRow(
                        icon: "folder.fill",
                        title: "Show on File Manager",
                        subtitle: "Wallpaper behind your files",
                        isOn: $showBackgroundOnFileManager
                    )
                    MenuRowDivider()

                    SettingsToggleRow(
                        icon: "line.3.horizontal",
                        title: "Show on Menu",
                        subtitle: "Wallpaper behind the Menu screen",
                        isOn: $showBackgroundOnMenu
                    )
                }
            }

            sectionFooter("Choose which screens show your custom background. Turn it on or off for each one above.")
        }
    }

    /// Preview with the Choose / Reset actions floating on it.
    private var backgroundPreview: some View {
        backgroundPreviewImage
            .frame(height: 150)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.iconBadge + 4, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: tokens.radii.iconBadge + 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge + 4, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 8) {
                    if settingsStore.backgroundImage != nil {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.easeInOut(duration: 0.2)) { settingsStore.clearBackgroundImage() }
                        } label: {
                            previewPill(icon: "arrow.uturn.backward", text: "Reset", destructive: true)
                        }
                        .buttonStyle(.plain)
                    }

                    PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                        previewPill(icon: "photo.on.rectangle",
                                    text: settingsStore.backgroundImage == nil ? "Choose" : "Change",
                                    destructive: false)
                    }
                }
                .padding(10)
            }
    }

    private func previewPill(icon: String, text: String, destructive: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
        }
        .foregroundColor(destructive ? tokens.colors.destructive : .white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
    }

    private var backgroundPreviewImage: some View {
        Group {
            if let backgroundImage = settingsStore.backgroundImage {
                // Photo as a non-interactive overlay: a scaledToFill image is far
                // bigger than its 150pt frame, and the overflow stays tappable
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
                    LinearGradient(colors: AppHeaderTheme.backgroundGradient,
                                   startPoint: .top, endPoint: .bottom)
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundColor(theme.soft)
                        Text("No custom background")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
            }
        }
    }

    // MARK: 4. Connections

    private var connectionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Connections", symbol: "link")

            MenuGroupedSection {
                NavigationLink {
                    TraktSettingsView()
                } label: {
                    SettingsRow(icon: "arrow.triangle.2.circlepath", title: "Trakt",
                                subtitle: traktSubtitle,
                                value: trakt.isConnected ? "Connected" : nil)
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                NavigationLink {
                    DriveSyncView(settingsStore: settingsStore) {
                        nameDraft = settingsStore.userName
                    }
                } label: {
                    SettingsRow(icon: "icloud.and.arrow.up", title: "Google Drive Sync",
                                subtitle: "Bookmarks, history, profile & background")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                NavigationLink {
                    APIManagerView()
                } label: {
                    SettingsRow(icon: "key.fill", title: "API Manager",
                                subtitle: APIKeyStatusCenter.shared.summary,
                                value: APIKeyStatusCenter.shared.attentionCount > 0
                                    ? "\(APIKeyStatusCenter.shared.attentionCount) to fix" : nil)
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                SettingsToggleRow(
                    icon: sync.busy ? "arrow.triangle.2.circlepath" : "icloud",
                    title: "Auto Sync · 24 Hours",
                    subtitle: autoSyncSubtitle,
                    subtitleColor: sync.autoFailed ? tokens.colors.destructive : nil,
                    isOn: Binding(get: { sync.autoSyncEnabled },
                                  set: { sync.setAutoSync($0) })
                )
            }
        }
    }

    /// "Last sync: 5 minutes ago · 5 Nov 2026, 3:45 PM" — falls back to the engine's
    /// own summary when nothing has synced yet, and shows it as-is when the last attempt failed.
    private var autoSyncSubtitle: String {
        if sync.autoFailed || lastAutoSyncAt <= 0 { return sync.autoSummary }
        let date = Date(timeIntervalSince1970: lastAutoSyncAt)
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .full
        let ago = rel.localizedString(for: date, relativeTo: Date())
        return "Last sync: \(ago) · \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private var traktSubtitle: String {
        guard trakt.isConnected else { return "Sync, watchlist & scrobbling" }
        return trakt.user.map { "@\($0.username)" } ?? "Sync, watchlist & scrobbling"
    }

    // MARK: 5. Data

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Data", symbol: "externaldrive.fill")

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

    // MARK: 6. About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("About", symbol: "info.circle.fill")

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
        VStack(spacing: 4) {
            Text(appDisplayName.uppercased())
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(2.5)
                .foregroundStyle(
                    LinearGradient(colors: tokens.colors.eyebrowGradient,
                                   startPoint: .leading, endPoint: .trailing)
                )
            Text(appVersionText)
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
        }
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



// MARK: - Shared Rows
// Icon badges follow the Accent Theme (AccentTheme.swift), so changing the theme
// recolors every settings row live.

struct SettingsIconBadge: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accent = AccentThemeManager.shared
    let icon: String

    var body: some View {
        let theme = accent.current
        ZStack {
            RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                .fill(
                    LinearGradient(colors: [theme.tile, theme.tile.opacity(0.65)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                .stroke(theme.soft.opacity(0.22), lineWidth: 0.8)
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.soft)
        }
        .frame(width: 34, height: 34)
    }
}

/// Navigation / button row. `value` is a short status shown on the right (e.g. the current theme name).
struct SettingsRow: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accent = AccentThemeManager.shared
    let icon: String
    let title: String
    let subtitle: String
    var value: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            if let value, !value.isEmpty {
                Text(value)
                    .font(tokens.typography.subtitle.weight(.semibold))
                    .foregroundColor(accent.current.soft)
                    .lineLimit(1)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

/// Same look as `SettingsRow`, with a switch instead of the chevron.
struct SettingsToggleRow: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accent = AccentThemeManager.shared
    let icon: String
    let title: String
    let subtitle: String
    var subtitleColor: Color? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(subtitleColor ?? tokens.colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(accent.current.accent)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .onChange(of: isOn) { _, _ in UISelectionFeedbackGenerator().selectionChanged() }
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
        VStack(alignment: .leading, spacing: 18) {
            restoreGroup
            backUpGroup
        }
        .disabled(isWorking)
    }

    /// Everything that brings data INTO the app.
    private var restoreGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Restore").menuSectionHeaderStyle()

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

                Button {
                    importsEverything = true
                    showFileImporter = true
                } label: {
                    SettingsRow(icon: "arrow.triangle.2.circlepath.circle", title: "Import Everything",
                                subtitle: "Restore a full app backup zip")
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    /// Everything that takes data OUT of the app.
    private var backUpGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Back Up").menuSectionHeaderStyle()

            MenuGroupedSection {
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
            }

            Text("Export Settings only covers preferences. Full App Backup also includes your data, history and bookmarks.")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .padding(.horizontal, 6)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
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
