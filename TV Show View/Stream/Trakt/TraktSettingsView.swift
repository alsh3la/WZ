import SwiftUI
import UIKit

/// Local stand-in for Grim's DS tokens (OLED black, graphite surfaces, minimal Trakt red).
enum TraktTheme {
    static let background = Color.black
    static let surface = Color(white: 0.09)
    static let stroke = Color.white.opacity(0.08)
    static let accent = Color(red: 0.93, green: 0.11, blue: 0.14)
    static let secondaryText = Color.white.opacity(0.6)
}

/// Present with `NavigationStack { TraktSettingsView(isModal: true) }` in a sheet, or push it.
struct TraktSettingsView: View {
    var isModal = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private let auth = TraktAuthManager.shared
    private let sync = TraktSyncManager.shared
    private let scrobbler = TraktScrobbleManager.shared
    @ObservedObject private var prefs = TraktPreferences.shared

    @State private var confirmDisconnect = false

    var body: some View {
        ZStack {
            TraktTheme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 20) {
                    accountCard
                    if auth.isConnected {
                        syncCard
                        actionsCard
                        disconnectButton
                    } else {
                        Text("Connect Trakt to sync your watchlist, watch history and playback progress, and to scrobble what you watch.")
                            .font(.footnote)
                            .foregroundStyle(TraktTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Trakt")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundStyle(TraktTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(.snappy, value: auth.state)
        .confirmationDialog("Disconnect Trakt?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task {
                    sync.resetForDisconnect()
                    await auth.disconnect()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your data stays on Trakt. Grim stops syncing and scrobbling.")
        }
        .task {
            await auth.restoreSession()   // idempotent; covers opening Settings before the streaming tab
            await auth.refreshProfile()
        }
    }

    // MARK: Account

    private var accountCard: some View {
        card {
            VStack(spacing: 16) {
                HStack(spacing: 14) {
                    avatar
                    VStack(alignment: .leading, spacing: 3) {
                        Text(auth.user?.displayName ?? (auth.isConnected ? "Trakt" : "Not connected"))
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(accountSubtitle)
                            .font(.footnote)
                            .foregroundStyle(accountSubtitleIsError ? TraktTheme.accent : TraktTheme.secondaryText)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                if !auth.isConnected {
                    Button {
                        auth.connect()
                    } label: {
                        HStack(spacing: 10) {
                            if auth.state == .authorizing { ProgressView().tint(.white) }
                            Text(isFailed ? "Reconnect with Trakt" : "Connect with Trakt")
                        }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(TraktTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(auth.state == .authorizing)

                    if let code = auth.deviceCode {
                        devicePanel(code)
                    } else {
                        Button {
                            auth.connectWithCode()
                        } label: {
                            Text("Sign in with a code instead")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(TraktTheme.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        .disabled(auth.state == .authorizing)
                    }
                }
            }
            .padding(16)
        }
    }

    private func devicePanel(_ code: TraktDeviceCode) -> some View {
        VStack(spacing: 12) {
            Text("Enter this code on Trakt, then approve Grim")
                .font(.footnote)
                .foregroundStyle(TraktTheme.secondaryText)
            Text(code.userCode)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                panelButton("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = code.userCode
                }
                panelButton("Open Trakt", systemImage: "safari") {
                    if let url = URL(string: code.verificationUrl) { openURL(url) }
                }
            }
            Button("Cancel") { auth.cancel() }
                .font(.footnote)
                .foregroundStyle(TraktTheme.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func panelButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(TraktTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var avatar: some View {
        Group {
            if let url = auth.user?.avatarURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    default: avatarPlaceholder
                    }
                }
            } else {
                avatarPlaceholder
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(TraktTheme.stroke, lineWidth: 1))
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Color(white: 0.14)
            Image(systemName: "person.fill").foregroundStyle(TraktTheme.secondaryText)
        }
    }

    private var isFailed: Bool {
        if case .failed = auth.state { return true }
        return false
    }

    private var accountSubtitleIsError: Bool { isFailed }

    private var accountSubtitle: String {
        switch auth.state {
        case .signedIn:
            if let user = auth.user { return "@\(user.username)" + (user.vip == true ? " · VIP" : "") }
            return "Connected"
        case .failed(let message): return message
        case .authorizing: return "Waiting for authorization…"
        case .signedOut: return "Sign in to sync and scrobble"
        }
    }

    // MARK: Toggles

    private var syncCard: some View {
        card {
            VStack(spacing: 0) {
                toggleRow("Sync Watch History", "Watched movies and episodes", $prefs.syncHistory)
                divider
                toggleRow("Sync Watchlist", "Adds both ways, never removes a favorite", $prefs.syncWatchlist)
                divider
                toggleRow("Sync Playback Progress", "Continue Watching and resume points", $prefs.syncProgress)
                divider
                toggleRow("Automatic Scrobbling", "Report what you play to Trakt", $prefs.autoScrobble)
                if let status = scrobbler.statusText {
                    divider
                    HStack {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(TraktTheme.secondaryText)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private func toggleRow(_ title: String, _ subtitle: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.white)
                Text(subtitle).font(.footnote).foregroundStyle(TraktTheme.secondaryText)
            }
        }
        .tint(TraktTheme.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Sync actions

    private var actionsCard: some View {
        card {
            VStack(spacing: 0) {
                Button {
                    Task { await sync.syncNow(force: true) }
                } label: {
                    HStack(spacing: 10) {
                        if sync.isSyncing {
                            ProgressView().tint(.white)
                            Text(sync.statusText ?? "Syncing…")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Sync Now")
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(sync.isSyncing)

                divider
                HStack {
                    Text("Last Successful Sync").foregroundStyle(.white)
                    Spacer(minLength: 8)
                    Text(prefs.lastSyncDate?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                        .font(.footnote)
                        .foregroundStyle(TraktTheme.secondaryText)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                if let error = sync.lastError {
                    divider
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(TraktTheme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private var disconnectButton: some View {
        Button(role: .destructive) {
            confirmDisconnect = true
        } label: {
            Text("Disconnect Trakt")
                .font(.body.weight(.semibold))
                .foregroundStyle(TraktTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(TraktTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(TraktTheme.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Pieces

    private var divider: some View {
        Divider().overlay(TraktTheme.stroke)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity)
            .background(TraktTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(TraktTheme.stroke, lineWidth: 1))
    }
}
