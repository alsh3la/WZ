//
//  UserScriptInstallSheet.swift
//  Grim
//
//  Install confirmation shown when a raw .user.js link is opened in the
//  browser, plus the metadata card shared with the Import page.
//

import SwiftUI

struct UserScriptPreviewCard: View {
    let metadata: GreasyForkScriptMetadata

    private var metaLine: String {
        var bits: [String] = []
        if let version = metadata.version { bits.append("v\(version)") }
        if let author = metadata.author { bits.append("by \(author)") }
        return bits.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(metadata.name)
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(BS.secondary)
            }
            if let description = metadata.description, !description.isEmpty {
                Text(description)
                    .font(.system(size: 14))
                    .foregroundColor(BS.secondary)
                    .lineLimit(3)
            }
            Text("Runs on: \(metadata.domainsSummary)")
                .font(.system(size: 12))
                .foregroundColor(BS.tertiary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UserScriptInstallSheet: View {
    let pending: PendingUserScript
    let onInstall: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppHeaderTheme.eyebrowText("INSTALL USERSCRIPT")

            BSCard { UserScriptPreviewCard(metadata: pending.metadata) }

            Button {
                onInstall()
                dismiss()
            } label: {
                Text("Install Script")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(BS.toggleTint)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button { dismiss() } label: {
                Text("Not Now")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(BS.secondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .presentationBackground(Color.black)
        .preferredColorScheme(.dark)
    }
}

#Preview {
    UserScriptInstallSheet(
        pending: PendingUserScript(
            metadata: GreasyForkScriptMetadata(name: "Example Script", version: "1.2", description: "Does a thing.", author: "rs"),
            code: "// ==UserScript==\n// ==/UserScript==",
            sourceURL: URL(string: "https://example.com/a.user.js")!
        ),
        onInstall: {}
    )
}
