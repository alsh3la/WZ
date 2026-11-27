//
//  UserScriptImportPage.swift
//  Grim
//
//  Import from a raw .user.js URL: fetch, validate, preview, save.
//

import SwiftUI
import UIKit

struct UserScriptImportPage: View {
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var isFetching = false
    @State private var errorMessage: String?
    @State private var fetched: PendingUserScript?

    private var trimmedURL: String { urlText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        BSScreen(
            eyebrow: "USER SCRIPTS · IMPORT",
            title: "Import Script",
            onBack: { dismiss() },
            content: {
                urlSection
                if let errorMessage { errorText(errorMessage) }
                if let fetched { previewSection(fetched) }
            }
        )
        .onAppear(perform: prefillFromClipboard)
    }

    private var urlSection: some View {
        BSSection(title: "Script URL", footer: "Paste a raw .user.js link from GreasyFork, Sleazyfork or any other host.") {
            TextField("", text: $urlText, prompt: Text("https://…/Name.user.js").foregroundColor(BS.tertiary))
                .font(.system(size: 15, design: .monospaced))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            BSDivider()
            BSActionRow(
                title: isFetching ? "Fetching…" : "Fetch & Preview",
                isDisabled: trimmedURL.isEmpty || isFetching,
                trailing: isFetching ? AnyView(ProgressView().tint(.white)) : nil
            ) { fetch() }
        }
    }

    private func errorText(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundColor(BS.red)
            .padding(.horizontal, 4)
    }

    private func previewSection(_ pending: PendingUserScript) -> some View {
        let existing = UserScriptManager.shared.existing(for: pending.metadata)
        return BSSection(title: "Preview",
                         footer: existing == nil ? nil : "Already installed: saving updates it and keeps its settings and stored data.") {
            UserScriptPreviewCard(metadata: pending.metadata)
            BSDivider()
            BSActionRow(title: existing == nil ? "Save Script" : "Update Script") {
                UserScriptManager.shared.install(pending)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
        }
    }

    private func prefillFromClipboard() {
        guard urlText.isEmpty, UIPasteboard.general.hasStrings,
              let clip = UIPasteboard.general.string, clip.hasPrefix("http") else { return }
        urlText = clip
    }

    private func fetch() {
        guard let url = URL(string: trimmedURL), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            errorMessage = "Enter a valid http(s) link."
            return
        }
        dismissKeyboard()
        errorMessage = nil
        fetched = nil
        isFetching = true
        Task {
            do {
                fetched = try await UserScriptFetcher.fetch(url)
            } catch {
                errorMessage = error.localizedDescription
            }
            isFetching = false
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

#Preview {
    NavigationStack { UserScriptImportPage() }
        .preferredColorScheme(.dark)
}
