//
//  ResearchPanelView.swift
//  Live Intelligence UI — the research browser on screen ("Show the browser while it reads").
//
//  Appears in the chat only while the browser agent works in visible mode. It shows Grim's own
//  research web view live (search results, then each page it reads), what it's doing, and a Stop
//  button that cancels the whole turn. In background mode nothing is shown here; the typing
//  indicator carries the status line instead.
//

import SwiftUI

struct ResearchPanelView: View {
    var onStop: () -> Void

    @ObservedObject private var session = BrowserResearchSession.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @State private var collapsed = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        if session.isActive && session.isVisibleMode {
            VStack(alignment: .leading, spacing: 8) {
                header
                if !collapsed {
                    ResearchWebViewHost(session: session)
                        .frame(height: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tokens.colors.divider, lineWidth: 0.5))
                        .allowsHitTesting(false)          // watch only; the agent drives it
                        .accessibilityLabel("Research browser")
                }
                footer
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .animation(.easeOut(duration: 0.2), value: collapsed)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.statusText.isEmpty ? "Opening the research browser…" : session.statusText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let host = session.currentURL?.host {
                    Text(host.replacingOccurrences(of: "www.", with: ""))
                        .font(.system(size: 11))
                        .foregroundColor(accent.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Button {
                collapsed.toggle()
            } label: {
                Image(systemName: collapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(collapsed ? "Show browser" : "Hide browser")
            Button {
                session.stop()
                onStop()
            } label: {
                Text("Stop")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.red.opacity(0.85)))
            }
            .buttonStyle(.plain)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield").font(.system(size: 10, weight: .semibold))
            Text("Private research browser · no sign-ins or cookies · \(session.pagesRead.count) page\(session.pagesRead.count == 1 ? "" : "s") read")
                .lineLimit(1)
        }
        .font(.system(size: 10))
        .foregroundColor(tokens.colors.textSecondary)
    }
}
