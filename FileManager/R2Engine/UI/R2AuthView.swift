//
//  R2AuthView.swift
//  R2Engine
//
//  Sign-in screen with its own header (no NavigationView → no nested nav bar).
//  Two methods: API token (recommended) and access keys.
//

import Foundation
import SwiftUI

public struct R2AuthView: View {

    @ObservedObject var auth: R2AuthManager
    var onClose: (() -> Void)?
    var onAuthenticated: () -> Void

    public init(auth: R2AuthManager = .shared,
                onClose: (() -> Void)? = nil,
                onAuthenticated: @escaping () -> Void = {}) {
        self.auth = auth
        self.onClose = onClose
        self.onAuthenticated = onAuthenticated
    }

    enum Mode: String, CaseIterable, Identifiable {
        case token = "API Token"
        case keys  = "Access Keys"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .token
    @State private var accountId = ""
    @State private var apiToken = ""
    @State private var accessKeyId = ""
    @State private var secretAccessKey = ""
    @State private var jurisdiction = ""
    @State private var errorText: String?
    @State private var isLoading = false

    public var body: some View {
        VStack(spacing: 0) {
            R2HeaderBar(eyebrow: "CLOUDFLARE R2", onClose: onClose) {
                Text("Sign in")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
            Form {
                Section {
                    Picker("Sign-in method", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                switch mode {
                case .token: tokenSection
                case .keys:  keysSection
                }
                if let errorText {
                    Section {
                        Text(errorText).font(.footnote).foregroundColor(.red)
                    }
                    .listRowBackground(R2Theme.card)
                }
            }
            .scrollContentBackground(.hidden)
            .disabled(isLoading)
        }
        .background(R2Theme.background.ignoresSafeArea())
        .onChange(of: mode) { _, _ in errorText = nil }
    }

    // MARK: Sections

    @ViewBuilder private var tokenSection: some View {
        Section {
            SecureField("Cloudflare API token", text: $apiToken)
                .textContentType(.password)
            TextField("Account ID (optional)", text: $accountId)
                .textContentType(.none)
            jurisdictionPicker
        } header: {
            Text("API token")
        } footer: {
            Text("Create a token with “Workers R2 Storage: Edit”. The R2 access keys are derived from it automatically. The Account ID is only needed if the token can see more than one account. This sign-in also fetches your synced API keys (Settings › API Manager).")
        }
        .listRowBackground(R2Theme.card)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)

        Section {
            submitButton("Sign in", disabled: apiToken.r2Trimmed.isEmpty) {
                try await auth.signIn(apiToken: apiToken, accountId: accountId,
                                      jurisdiction: jurisdiction)
            }
        }
        .listRowBackground(R2Theme.card)
    }

    @ViewBuilder private var keysSection: some View {
        Section {
            TextField("Account ID", text: $accountId)
            SecureField("Access Key ID", text: $accessKeyId)
            SecureField("Secret Access Key", text: $secretAccessKey)
            jurisdictionPicker
        } header: {
            Text("R2 S3 credentials")
        } footer: {
            Text("Works for browsing and transferring files, and for fetching your synced API keys. Creating or deleting buckets additionally needs an API token — use the API Token method for that.")
        }
        .listRowBackground(R2Theme.card)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)

        Section {
            submitButton("Sign in",
                         disabled: accountId.r2Trimmed.isEmpty || accessKeyId.r2Trimmed.isEmpty
                                   || secretAccessKey.r2Trimmed.isEmpty) {
                try await auth.signInWithAccessKeys(accountId: accountId,
                                                    accessKeyId: accessKeyId,
                                                    secretAccessKey: secretAccessKey,
                                                    apiToken: nil,
                                                    jurisdiction: jurisdiction)
            }
        }
        .listRowBackground(R2Theme.card)
    }

    private var jurisdictionPicker: some View {
        Picker("Jurisdiction", selection: $jurisdiction) {
            Text("Default").tag("")
            Text("EU").tag("eu")
            Text("FedRAMP").tag("fedramp")
        }
    }

    private func submitButton(_ title: String, disabled: Bool,
                              action: @escaping () async throws -> Void) -> some View {
        Button {
            errorText = nil
            isLoading = true
            Task { @MainActor in
                do {
                    try await action()
                    onAuthenticated()
                } catch {
                    let e = R2Error.from(error)
                    if e != .cancelled { errorText = e.localizedDescription }
                }
                isLoading = false
            }
        } label: {
            HStack {
                Spacer()
                if isLoading { ProgressView() } else { Text(title).fontWeight(.semibold) }
                Spacer()
            }
        }
        .disabled(isLoading || disabled)
    }
}
