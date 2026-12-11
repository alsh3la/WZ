//
//  JellyfinSetupView.swift
//  RS Infinity
//
//  First-time Jellyfin connection flow. Chosen from the Watch tab's long-press
//  menu ("Jellyfin" option); it then fills the Watch tab like Movies / TV Shows.
//
//  JellyfinEntryView  – the Watch tab content (or a sheet). Shows the setup screen
//                       when no server is saved yet, otherwise goes straight to
//                       JellyfinMainView (your library).
//  JellyfinSetupView  – welcome + server URL / username / password form that
//                       authenticates through JellyfinClient.shared and hands
//                       control back on success.
//
//  Uses only types from the existing Jellyfin files (JF tokens,
//  JellyfinClient, UIKitFloatingTextField, JFAuroraBackground, ...).
//

import SwiftUI

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinEntryView  –  setup when needed, library otherwise
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinEntryView: View {
    /// `true` when shown as the Watch tab's content (no ✕ button, tab-bar spacing).
    var embedded: Bool = false
    /// Space to reserve above the floating tab bar when embedded.
    var bottomInset: CGFloat = 0

    @State private var isConnected = JellyfinClient.shared.isConnected

    var body: some View {
        ZStack {
            if isConnected {
                JellyfinMainView(embedded: embedded, bottomInset: bottomInset)
                    .transition(.opacity)
            } else {
                JellyfinSetupView(embedded: embedded, bottomInset: bottomInset) {
                    withAnimation(JF.Motion.easeInOut) {
                        isConnected = JellyfinClient.shared.isConnected
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinSetupView
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinSetupView: View {

    /// Embedded in the Watch tab: hides the ✕ button.
    var embedded: Bool = false
    /// Extra bottom scroll space so the form clears the floating tab bar.
    var bottomInset: CGFloat = 0
    /// Called once authentication succeeded and credentials are saved.
    var onConnected: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    @State private var serverURL = ""
    @State private var username  = ""
    @State private var password  = ""
    @State private var isConnecting = false
    @State private var errorText: String? = nil
    @State private var didSucceed = false

    private var canSubmit: Bool {
        !serverURL.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        !isConnecting
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(uiColor: JF.surface).ignoresSafeArea()
            JFAuroraBackground().ignoresSafeArea()

            ScrollView {
                VStack(spacing: JF.Spacing.xxl) {
                    hero
                    stepsCard
                    formCard
                    connectButton
                    footnote
                    Spacer(minLength: 40 + bottomInset)
                }
                .padding(.top, embedded ? 24 : 56)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)

            // Close (sheet presentation only)
            if !embedded {
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                }
                .padding(.leading, JF.Spacing.lg)
                .padding(.top, JF.Spacing.md)
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: JF.Spacing.md) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(uiColor: JF.brand).opacity(0.45),
                                Color(uiColor: JF.brandPurple).opacity(0.18),
                                Color(uiColor: JF.brand).opacity(0)
                            ],
                            center: .center, startRadius: 4, endRadius: 90)
                    )
                    .frame(width: 180, height: 180)
                    .blur(radius: 6)

                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(JF.brandGradient(JF.brand, JF.brandDeep))
                    .frame(width: 92, height: 92)
                    .overlay(
                        Image(systemName: didSucceed ? "checkmark" : "play.fill")
                            .font(.system(size: 38, weight: .heavy))
                            .foregroundColor(.white)
                            .offset(x: didSucceed ? 0 : 2)
                    )
                    .shadow(color: Color(uiColor: JF.brand).opacity(0.45), radius: 22, x: 0, y: 12)
                    .modifier(JFFloatEffect())
            }

            VStack(spacing: 6) {
                Text("Set Up Jellyfin")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundColor(Color(uiColor: JF.text1))
                Text("Connect your server once and your whole\nlibrary is ready to stream or download.")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(uiColor: JF.text2))
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: Steps

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: JF.Spacing.md) {
            stepRow(1, "Enter your server address",
                    "Include the port, usually 8096 — e.g. http://192.168.1.10:8096")
            stepRow(2, "Sign in with your Jellyfin account",
                    "The same username and password you use on the web app.")
            stepRow(3, "Start watching",
                    "Your credentials are saved in the Keychain on this device only.")
        }
        .padding(JF.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: JF.glass))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                .stroke(Color(uiColor: JF.stroke), lineWidth: 1)
        )
        .padding(.horizontal, JF.Spacing.lg)
    }

    private func stepRow(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: JF.Spacing.md) {
            Text("\(n)")
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(JF.brandGradient()))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text1))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(uiColor: JF.text3))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Form

    private var formCard: some View {
        VStack(spacing: 0) {
            UIKitFloatingTextField(
                title: "Server URL",
                placeholder: "http://192.168.1.10:8096",
                text: $serverURL,
                keyboardType: .URL,
                leadingIcon: UIImage(systemName: "server.rack"),
                returnKeyType: .next,
                onSubmit: {}
            )
            .frame(height: 64)
            Divider().background(Color(uiColor: JF.stroke))

            UIKitFloatingTextField(
                title: "Username",
                placeholder: "username",
                text: $username,
                keyboardType: .default,
                leadingIcon: UIImage(systemName: "person.crop.circle"),
                returnKeyType: .next,
                onSubmit: {}
            )
            .frame(height: 64)
            Divider().background(Color(uiColor: JF.stroke))

            UIKitFloatingTextField(
                title: "Password",
                placeholder: "••••••••",
                text: $password,
                isSecure: true,
                keyboardType: .default,
                leadingIcon: UIImage(systemName: "lock.fill"),
                returnKeyType: .go,
                onSubmit: { connect() }
            )
            .frame(height: 64)
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                .stroke(Color(uiColor: errorText == nil ? JF.strokeStrong : JF.danger.withAlphaComponent(0.6)),
                        lineWidth: 1)
        )
        .shadow(color: Color(uiColor: JF.shadow).opacity(0.14), radius: 28, x: 0, y: 14)
        .padding(.horizontal, JF.Spacing.lg)
    }

    // MARK: Connect button + error

    private var connectButton: some View {
        VStack(spacing: JF.Spacing.md) {
            if let errorText {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(errorText)
                        .font(.system(size: 12, weight: .medium))
                        .multilineTextAlignment(.leading)
                }
                .foregroundColor(Color(uiColor: JF.danger))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, JF.Spacing.xl)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            JFShimmerButton {
                connect()
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(JF.brandGradient(JF.brand, JF.brandDeep))
                        .frame(height: 54)
                        .opacity(canSubmit || isConnecting ? 1 : 0.7)
                        .shadow(color: Color(uiColor: JF.brand).opacity(0.45), radius: 16, x: 0, y: 10)

                    if isConnecting {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("Connecting…")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(.white)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text("Connect to Server")
                                .font(.system(size: 15.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                    }
                }
            }
            .disabled(isConnecting)
            .padding(.horizontal, JF.Spacing.lg)
        }
        .animation(JF.Motion.easeOut, value: errorText)
    }

    private var footnote: some View {
        HStack(spacing: JF.Spacing.xs) {
            Image(systemName: "lock.shield.fill").font(.system(size: 10))
            Text("Credentials are stored securely on this device only.")
                .font(.system(size: 11))
        }
        .foregroundColor(Color(uiColor: JF.text3))
    }

    // MARK: Actions

    /// Adds a scheme when the user typed just "192.168.1.10:8096".
    private func normalisedURL(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return t }
        return "http://\(t)"
    }

    private func connect() {
        guard !isConnecting else { return }
        // Tell the user what's missing instead of ignoring the tap.
        if serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            errorText = "Enter your server address, e.g. http://192.168.1.10:8096"
            return
        }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            errorText = "Enter your Jellyfin username."
            return
        }
        errorText = nil
        isConnecting = true
        let url  = normalisedURL(serverURL)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = password

        Task { @MainActor in
            do {
                try await JellyfinClient.shared.authenticate(
                    serverURL: url, username: user, password: pass)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                isConnecting = false
                withAnimation(JF.Motion.springSnappy) { didSucceed = true }
                // Brief beat so the checkmark registers before the library appears.
                try? await Task.sleep(nanoseconds: 600_000_000)
                onConnected()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                isConnecting = false
                errorText = friendlyMessage(for: error)
            }
        }
    }

    private func friendlyMessage(for error: Error) -> String {
        if let urlErr = error as? URLError {
            let code = urlErr.errorCode
            switch urlErr.code {
            case .appTransportSecurityRequiresSecureConnection:
                return "iOS blocked this plain-HTTP address (error \(code)). Use https://, or add an App Transport Security exception for local networks in Info.plist."
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost:
                return "Couldn't reach the server (error \(code)). Check the address and port and that you're on the same network. If this is the first run, allow Local Network access for the app in Settings › Privacy & Security › Local Network (the Info.plist also needs NSLocalNetworkUsageDescription)."
            default:
                return "\(urlErr.localizedDescription) (error \(code))"
            }
        }
        return error.localizedDescription
    }
}
