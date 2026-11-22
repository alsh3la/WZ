//
//  APIKeySyncLogView.swift
//  Grim · API Keys
//
//  Redacted sync history (time, trigger, outcome, cf-ray), rollback and "accept older".
//

import SwiftUI

struct APIKeySyncLogView: View {
    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @State private var confirmRollback = false
    @State private var message: String?

    private var center: APIKeyStatusCenter { APIKeyStatusCenter.shared }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("KEYS · HISTORY")
                        .font(tokens.typography.eyebrow)
                        .tracking(tokens.typography.eyebrowTracking)
                        .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                        startPoint: .leading, endPoint: .trailing))
                    Text("Sync Log")
                        .font(tokens.typography.largeTitle)
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .padding(.top, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Recovery").menuSectionHeaderStyle()
                    MenuGroupedSection {
                        Button { confirmRollback = true } label: {
                            SettingsRow(icon: "clock.arrow.circlepath", title: "Roll Back to Previous Keys",
                                        subtitle: "Restore the set before the last update")
                        }
                        .buttonStyle(PressableRowStyle())
                        MenuRowDivider()
                        Button {
                            Task {
                                let o = await center.syncNow(.manual, allowOlder: true)
                                message = o.message
                            }
                        } label: {
                            SettingsRow(icon: "arrow.down.doc", title: "Accept Older keys.json",
                                        subtitle: "Apply the R2 copy even if it's older than this device's")
                        }
                        .buttonStyle(PressableRowStyle())
                        MenuRowDivider()
                        Button { UIPasteboard.general.string = diagnostics } label: {
                            SettingsRow(icon: "doc.on.doc", title: "Copy Diagnostics",
                                        subtitle: "Redacted log text for a bug report")
                        }
                        .buttonStyle(PressableRowStyle())
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Entries").menuSectionHeaderStyle()
                    MenuGroupedSection {
                        if center.log.isEmpty {
                            APIInfoRow(icon: "tray", title: "No entries yet", subtitle: "Syncs, publishes and rollbacks show up here.")
                        } else {
                            ForEach(Array(center.log.enumerated()), id: \.element.id) { i, e in
                                APIInfoRow(icon: e.ok ? "checkmark.circle" : "exclamationmark.triangle",
                                           title: "\(e.trigger.title) · \(e.date.formatted(date: .abbreviated, time: .shortened))",
                                           subtitle: e.requestID.map { "\(e.message) · cf-ray \($0)" } ?? e.message,
                                           subtitleColor: e.ok ? nil : tokens.colors.destructive)
                                if i < center.log.count - 1 { MenuRowDivider() }
                            }
                        }
                    }
                    if !center.log.isEmpty {
                        Button("Clear Log") { Task { await APIKeySync.shared.clearLog(); await center.refresh() } }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                            .padding(.horizontal, 6)
                    }
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await center.refresh() }
        .confirmationDialog("Roll back keys?", isPresented: $confirmRollback, titleVisibility: .visible) {
            Button("Roll Back") {
                Task {
                    do { message = try await APIKeySync.shared.rollback() ? "Rolled back." : "There is no previous set." }
                    catch { message = APIKeySync.describe(error) }
                    await center.refresh()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The previous synced set replaces the current one on this device. R2 isn't changed.")
        }
        .alert("Sync", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private var diagnostics: String {
        let lines = center.log.map { e in
            "\(e.date.ISO8601Format()) \(e.trigger.rawValue) \(e.ok ? "ok" : "fail") \(e.message)\(e.requestID.map { " cf-ray=\($0)" } ?? "")"
        }
        return APIKeyRedaction.scrub(lines.joined(separator: "\n"))
    }
}
