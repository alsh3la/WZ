//
//  APIKeyExportImportView.swift
//  Grim · API Keys
//
//  Export: every key this device uses, sealed in the keys.json envelope with its own passphrase.
//  Import: opens such a file and adds its keys as local overrides.
//

import SwiftUI
import UniformTypeIdentifiers

struct APIKeyExportImportView: View {
    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset

    @State private var exportPassphrase = ""
    @State private var exportConfirm = ""
    @State private var importPassphrase = ""
    @State private var importData: Data?
    @State private var importName: String?
    @State private var preview: KeysDocument?
    @State private var working: String?
    @State private var shareFile: ExportFile?
    @State private var showImporter = false
    @State private var message: String?

    struct ExportFile: Identifiable { let id = UUID(); let url: URL }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("KEYS · BACKUP")
                        .font(tokens.typography.eyebrow)
                        .tracking(tokens.typography.eyebrowTracking)
                        .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                        startPoint: .leading, endPoint: .trailing))
                    Text("Export & Import")
                        .font(tokens.typography.largeTitle)
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .padding(.top, 4)

                exportSection
                importSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollDismissesKeyboard(.interactively)
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .data]) { result in
            handlePicked(result)
        }
        .sheet(item: $shareFile, onDismiss: cleanupExport) { file in APIKeyShareSheet(items: [file.url]) }
        .alert("Keys", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
        .overlay {
            if let working {
                VStack(spacing: 10) { ProgressView(); Text(working).font(tokens.typography.subtitle) }
                    .padding(24)
                    .background(RoundedRectangle(cornerRadius: 18).fill(tokens.colors.groupBackground))
            }
        }
        .onDisappear { importPassphrase = ""; exportPassphrase = ""; exportConfirm = "" }
    }

    // MARK: Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Export").menuSectionHeaderStyle()
            MenuGroupedSection {
                APIFieldRow(label: "File passphrase", text: $exportPassphrase, secure: true, placeholder: "At least 8 characters")
                MenuRowDivider()
                APIFieldRow(label: "Confirm", text: $exportConfirm, secure: true)
                MenuRowDivider()
                Button { export() } label: {
                    SettingsRow(icon: "square.and.arrow.up", title: "Export Encrypted File",
                                subtitle: "AES-GCM · same format as keys.json")
                }
                .buttonStyle(PressableRowStyle())
                .disabled(working != nil)
            }
            Text("Use a different passphrase from the sync one. The file never stays in the app: it goes straight to the share sheet and is deleted afterwards.")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .padding(.horizontal, 6)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func export() {
        guard exportPassphrase == exportConfirm else { message = "The passphrases don't match."; return }
        guard exportPassphrase.count >= 8 else { message = APIKeyError.passphraseTooShort.localizedDescription; return }
        let pass = exportPassphrase
        working = "Encrypting…"
        Task {
            defer { working = nil }
            let doc = await APIKeyResolver.shared.effectiveDocument()
            do {
                let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                    let salt = KeysCrypto.randomSalt()
                    let key = try KeysCrypto.deriveKey(passphrase: pass, salt: salt, iterations: KeysCrypto.defaultIterations)
                    return try KeysCrypto.sealDocument(doc, keyData: key, salt: salt)
                }.value
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("Grim-API-Keys.json")
                try? FileManager.default.removeItem(at: url)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                exportPassphrase = ""
                exportConfirm = ""
                shareFile = ExportFile(url: url)
            } catch {
                message = APIKeySync.describe(error)
            }
        }
    }

    private func cleanupExport() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Grim-API-Keys.json")
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Import

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Import").menuSectionHeaderStyle()
            MenuGroupedSection {
                Button { showImporter = true } label: {
                    SettingsRow(icon: "doc.badge.arrow.up", title: importName ?? "Choose File",
                                subtitle: importData == nil ? "An exported keys file or a keys.json" : "Ready to open")
                }
                .buttonStyle(PressableRowStyle())
                if importData != nil {
                    MenuRowDivider()
                    APIFieldRow(label: "File passphrase", text: $importPassphrase, secure: true)
                    MenuRowDivider()
                    if let preview {
                        let ids = preview.usable(env: .current).keys.map(APIProviderRegistry.name).sorted()
                        Button { apply(preview) } label: {
                            SettingsRow(icon: "square.and.arrow.down", title: "Add \(ids.count) Key\(ids.count == 1 ? "" : "s")",
                                        subtitle: ids.isEmpty ? "Nothing usable on this build" : APIKeyUIText.list(ids) + " · as local overrides")
                        }
                        .buttonStyle(PressableRowStyle())
                        .disabled(ids.isEmpty)
                    } else {
                        Button { open() } label: {
                            SettingsRow(icon: "lock.open", title: "Open File", subtitle: "Shows what's inside before anything changes")
                        }
                        .buttonStyle(PressableRowStyle())
                        .disabled(importPassphrase.isEmpty || working != nil)
                    }
                }
            }
        }
    }

    private func handlePicked(_ result: Result<URL, Error>) {
        preview = nil
        importPassphrase = ""
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                importData = try Data(contentsOf: url)
                importName = url.lastPathComponent
            } catch {
                message = error.localizedDescription
            }
        case .failure(let error):
            message = error.localizedDescription
        }
    }

    private func open() {
        guard let data = importData else { return }
        let pass = importPassphrase
        working = "Opening…"
        Task {
            defer { working = nil }
            do {
                preview = try await Task.detached(priority: .userInitiated) { () throws -> KeysDocument in
                    try KeysCrypto.openDocument(data, trusted: [:]) { salt, iterations in
                        try KeysCrypto.deriveKey(passphrase: pass, salt: salt, iterations: iterations)
                    }
                }.value
            } catch {
                message = APIKeySync.describe(error)
            }
        }
    }

    private func apply(_ doc: KeysDocument) {
        Task {
            do {
                let n = try await APIKeyResolver.shared.importOverrides(doc)
                message = "Added \(n) key\(n == 1 ? "" : "s") as local overrides. Publish Keys to R2 to share them."
                importData = nil
                importName = nil
                preview = nil
                importPassphrase = ""
            } catch {
                message = APIKeySync.describe(error)
            }
        }
    }
}

struct APIKeyShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
