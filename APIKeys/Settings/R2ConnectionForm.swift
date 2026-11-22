//
//  R2ConnectionForm.swift
//  Grim · API Keys
//
//  Where keys.json lives: credential source (the R2 sign-in or a read-only key pair), bucket,
//  object path, passphrase, optional signing key. Test Connection fetches and opens the file
//  without saving anything.
//

import SwiftUI

struct R2ConnectionForm: View {
    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = R2AuthManager.shared

    @State private var source: APIKeySyncConfig.CredentialSource = .r2SignIn
    @State private var bucket = ""
    @State private var objectKey = "config/keys.json"
    @State private var accountId = ""
    @State private var accessKeyId = ""
    @State private var secretAccessKey = ""
    @State private var jurisdiction = ""
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var hasStoredPassphrase = false
    @State private var signingKey = ""
    @State private var loaded = false

    @State private var testing = false
    @State private var testResult: (ok: Bool, message: String)?
    @State private var errorText: String?
    @State private var confirmRemove = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                sourceSection
                locationSection
                passphraseSection
                signatureSection
                actionsSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { save() }.fontWeight(.semibold)
            }
        }
        .onAppear(perform: load)
        .alert("R2 Connection", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .confirmationDialog("Remove sync setup?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                APIKeySyncSecrets.clearAll()
                Task { await APIKeyStatusCenter.shared.refresh() }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes the connection and passphrase from this device. Synced keys already on the device stay until you forget them.")
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("R2 · KEYS.JSON")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("R2 Connection")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    private func title(_ s: String) -> some View { Text(s).menuSectionHeaderStyle() }

    private func note(_ s: String) -> some View {
        Text(s)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Credentials")
            MenuGroupedSection {
                Picker("Credentials", selection: $source) {
                    ForEach(APIKeySyncConfig.CredentialSource.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.vertical, tokens.spacing.rowVerticalPadding)
                .padding(.horizontal, tokens.spacing.rowHorizontalPadding)

                MenuRowDivider()

                if source == .r2SignIn {
                    APIInfoRow(icon: auth.authRecord == nil ? "person.crop.circle.badge.xmark" : "person.crop.circle.badge.checkmark",
                               title: auth.authRecord == nil ? "Not signed in to R2" : "Using your R2 sign-in",
                               subtitle: auth.authRecord == nil
                                   ? "Sign in from Library → long-press → Cloudflare R2, or use a read-only key."
                                   : "The same credentials as the R2 browser.")
                } else {
                    APIFieldRow(label: "Account ID", text: $accountId)
                    MenuRowDivider()
                    APIFieldRow(label: "Access Key ID", text: $accessKeyId, secure: true)
                    MenuRowDivider()
                    APIFieldRow(label: "Secret Access Key", text: $secretAccessKey, secure: true)
                    MenuRowDivider()
                    Picker("Jurisdiction", selection: $jurisdiction) {
                        Text("Default").tag("")
                        Text("EU").tag("eu")
                        Text("FedRAMP").tag("fedramp")
                    }
                    .padding(.vertical, tokens.spacing.rowVerticalPadding)
                    .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                }
            }
            note(source == .r2SignIn
                 ? "Simplest. The R2 sign-in token can also write and delete, so a read-only key is safer."
                 : "Create an R2 API token with “Object Read only”, scoped to this bucket. Stored in the Keychain on this device only.")
        }
    }

    private var locationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Location")
            MenuGroupedSection {
                APIFieldRow(label: "Bucket", text: $bucket)
                MenuRowDivider()
                APIFieldRow(label: "Object path", text: $objectKey)
            }
            note("Endpoint: \(endpointText)")
        }
    }

    private var endpointText: String {
        if source == .dedicated {
            let c = R2Credentials(accountId: accountId, accessKeyId: "", secretAccessKey: "",
                                  jurisdiction: jurisdiction.isEmpty ? nil : jurisdiction)
            return accountId.isEmpty ? "enter the Account ID" : c.endpointHost
        }
        return auth.authRecord?.credentials.endpointHost ?? "from your R2 sign-in"
    }

    private var passphraseSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Passphrase")
            MenuGroupedSection {
                APIFieldRow(label: hasStoredPassphrase ? "New passphrase" : "Passphrase", text: $passphrase, secure: true,
                            placeholder: hasStoredPassphrase ? "Saved · type to change" : "At least 8 characters")
                MenuRowDivider()
                APIFieldRow(label: "Confirm", text: $confirmPassphrase, secure: true)
            }
            note("Encrypts keys.json. You enter it once per install; it stays in this device's Keychain. Lose it and you re-publish from a device that still has the keys.")
        }
    }

    private var signatureSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Signature (Optional)")
            MenuGroupedSection {
                APIFieldRow(label: "Ed25519 public key", text: $signingKey, placeholder: "base64, from publish-keys genkey")
            }
            note("When set, a keys.json that isn't signed by this key is refused. Leave empty to accept any file that opens with the passphrase (in-app Publish doesn't sign).")
        }
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            MenuGroupedSection {
                Button { test() } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(icon: "bolt.horizontal.circle")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Test Connection")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text(testResult?.message ?? "Fetches keys.json and tries the passphrase. Saves nothing.")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(testResult.map { $0.ok ? tokens.colors.textSecondary : tokens.colors.destructive }
                                                 ?? tokens.colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        if testing { ProgressView() }
                    }
                    .padding(.vertical, tokens.spacing.rowVerticalPadding)
                    .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableRowStyle())
                .disabled(testing)

                if loaded, APIKeySyncSecrets.loadConfig() != nil {
                    MenuRowDivider()
                    Button { confirmRemove = true } label: {
                        SettingsRow(icon: "trash", title: "Remove Sync Setup", subtitle: "Connection and passphrase")
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    // MARK: Logic

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let c = APIKeySyncSecrets.loadConfig() {
            source = c.source
            bucket = c.bucket
            objectKey = c.objectKey
            if let d = c.dedicated {
                accountId = d.accountId
                accessKeyId = d.accessKeyId
                secretAccessKey = d.secretAccessKey
                jurisdiction = d.jurisdiction ?? ""
            }
            signingKey = c.trustedSigningKeys["default"] ?? c.trustedSigningKeys.values.first ?? ""
        }
        hasStoredPassphrase = APIKeySyncSecrets.hasPassphrase
    }

    private func draftConfig() -> APIKeySyncConfig {
        var c = APIKeySyncConfig()
        c.source = source
        c.bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        c.objectKey = objectKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if source == .dedicated {
            c.dedicated = R2Credentials(accountId: accountId.trimmingCharacters(in: .whitespacesAndNewlines),
                                        accessKeyId: accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines),
                                        secretAccessKey: secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                        jurisdiction: jurisdiction.isEmpty ? nil : jurisdiction)
        }
        let key = signingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { c.trustedSigningKeys = ["default": key] }
        return c
    }

    /// Typed passphrase if any, else the saved one. nil + error when the two fields disagree.
    private func effectivePassphrase() -> (String?, String?) {
        if passphrase.isEmpty && confirmPassphrase.isEmpty { return (APIKeySyncSecrets.loadPassphrase(), nil) }
        guard passphrase == confirmPassphrase else { return (nil, "The passphrases don't match.") }
        guard passphrase.count >= 8 else { return (nil, APIKeyError.passphraseTooShort.localizedDescription) }
        return (passphrase, nil)
    }

    private func validate(_ c: APIKeySyncConfig) -> String? {
        if !c.isConfigured { return "Enter a bucket and an object path." }
        if c.source == .dedicated, c.dedicated?.isComplete != true { return "Enter the Account ID, Access Key ID and Secret." }
        let key = signingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, Data(base64Encoded: key)?.count != 32 { return "The signing key must be a base64 Ed25519 public key (32 bytes)." }
        return nil
    }

    private func test() {
        let c = draftConfig()
        if let problem = validate(c) { testResult = (false, problem); return }
        let (pass, problem) = effectivePassphrase()
        if let problem { testResult = (false, problem); return }
        testing = true
        testResult = nil
        Task {
            let r = await APIKeySync.shared.testConnection(c, passphrase: pass)
            testResult = r
            testing = false
        }
    }

    private func save() {
        let c = draftConfig()
        if let problem = validate(c) { errorText = problem; return }
        let (pass, problem) = effectivePassphrase()
        if let problem { errorText = problem; return }
        guard let pass else { errorText = APIKeyError.passphraseMissing.localizedDescription; return }
        do {
            try APIKeySyncSecrets.saveConfig(c)
            if pass != APIKeySyncSecrets.loadPassphrase() { try APIKeySyncSecrets.savePassphrase(pass) }
        } catch {
            errorText = APIKeySync.describe(error)
            return
        }
        passphrase = ""
        confirmPassphrase = ""
        Task { await APIKeyStatusCenter.shared.syncNow(.configChanged) }
        dismiss()
    }
}

/// Labelled text field row in the Settings style.
struct APIFieldRow: View {
    @Environment(\.menuTokens) private var tokens
    let label: String
    @Binding var text: String
    var secure = false
    var placeholder: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
            Group {
                if secure {
                    SecureField(placeholder ?? label, text: $text)
                        .textContentType(.password)
                        .privacySensitive()
                } else {
                    TextField(placeholder ?? label, text: $text)
                }
            }
            .font(tokens.typography.title)
            .foregroundColor(tokens.colors.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }
}
