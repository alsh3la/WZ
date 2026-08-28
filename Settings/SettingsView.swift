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

    @State private var showImportURLPrompt = false
    @State private var importURLString = ""
    @State private var showFileImporter = false
    @State private var isImporting = false
    @State private var importErrorMessage: String?
    @State private var showImportError = false

    var body: some View {
        scrollContent
            .menuScreenBackground(image: nil)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(PickerChangeHandlers(
                profilePickerItem: $profilePickerItem,
                backgroundPickerItem: $backgroundPickerItem,
                settingsStore: settingsStore,
                loadImage: loadImage
            ))
            .onAppear { nameDraft = settingsStore.userName }
            .onDisappear(perform: commitNameDraft)
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json],
                          onCompletion: handleFileImportResult)
            .modifier(ImportAlerts(
                showImportURLPrompt: $showImportURLPrompt,
                importURLString: $importURLString,
                showImportError: $showImportError,
                importErrorMessage: $importErrorMessage,
                onImportFromURL: importFromURLTapped
            ))
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                profileSection
                backgroundSection
                importSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
    }

    private func handleFileImportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            runImport { try await settingsStore.importSettings(fromLocalFile: url) }
        case .failure(let error):
            importErrorMessage = error.localizedDescription
            showImportError = true
        }
    }

    private func importFromURLTapped() {
        runImport { try await settingsStore.importSettings(fromRemoteJSON: importURLString) }
    }

    private func runImport(_ operation: @escaping () async throws -> Void) {
        isImporting = true
        Task {
            do {
                try await operation()
            } catch {
                importErrorMessage = error.localizedDescription
                showImportError = true
            }
            isImporting = false
            nameDraft = settingsStore.userName
        }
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

            MenuGroupedSection {
                HStack(spacing: tokens.spacing.avatarSpacing) {
                    profileAvatar

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Your Name", text: $nameDraft)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                            .textContentType(.name)
                            .submitLabel(.done)
                            .onSubmit(commitNameDraft)

                        PhotosPicker(selection: $profilePickerItem, matching: .images) {
                            Text(settingsStore.profileImage == nil ? "Add Photo" : "Change Photo")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.accent)
                        }

                        if settingsStore.profileImage != nil {
                            Button(role: .destructive) {
                                settingsStore.clearProfileImage()
                            } label: {
                                Text("Remove Photo")
                                    .font(tokens.typography.subtitle)
                                    .foregroundColor(tokens.colors.destructive)
                            }
                        }
                    }

                    Spacer()
                }
                .padding(.vertical, tokens.spacing.rowVerticalPadding)
                .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            }
        }
    }

    private func commitNameDraft() {
        settingsStore.setUserName(nameDraft)
    }

    private var profileAvatar: some View {
        Group {
            if let image = settingsStore.profileImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle().fill(tokens.colors.accents.neutral.background)
                    Image(systemName: "person.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(tokens.colors.accents.neutral.foreground)
                }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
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
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private var backgroundPreview: some View {
        Group {
            if let backgroundImage = settingsStore.backgroundImage {
                Image(uiImage: backgroundImage)
                    .resizable()
                    .scaledToFill()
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
    }

    // MARK: Import Section

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Import Settings").menuSectionHeaderStyle()

            MenuGroupedSection {
                Button {
                    importURLString = ""
                    showImportURLPrompt = true
                } label: {
                    importRow(icon: "link", title: "Import from URL",
                              subtitle: "Restore from a hosted settings.json")
                }
                .buttonStyle(PressableRowStyle())
                .disabled(isImporting)

                MenuRowDivider()

                Button {
                    showFileImporter = true
                } label: {
                    importRow(icon: "doc.badge.arrow.up", title: "Import from File",
                              subtitle: "Pick a settings.json from Files")
                }
                .buttonStyle(PressableRowStyle())
                .disabled(isImporting)
            }

            if isImporting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Importing…")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(.top, 4)
            }
        }
    }

    private func importRow(icon: String, title: String, subtitle: String) -> some View {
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

/// Wires the two PhotosPicker selections to their store setters.
private struct PickerChangeHandlers: ViewModifier {
    @Binding var profilePickerItem: PhotosPickerItem?
    @Binding var backgroundPickerItem: PhotosPickerItem?
    let settingsStore: AppSettingsStore
    let loadImage: (PhotosPickerItem?, @escaping (UIImage) -> Void) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: profilePickerItem) { _, newItem in
                loadImage(newItem) { settingsStore.setProfileImage($0) }
            }
            .onChange(of: backgroundPickerItem) { _, newItem in
                loadImage(newItem) { settingsStore.setBackgroundImage($0) }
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
