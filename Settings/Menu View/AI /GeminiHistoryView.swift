//
//  GeminiHistoryView.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiHistoryView.swift
//  Gemini engine — saved chats: tap to resume, swipe to delete.
//

import SwiftUI

struct GeminiHistoryView: View {
    @ObservedObject private var model = GeminiChatModel.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 16)
                .padding(.bottom, 10)

            if model.chats.isEmpty {
                Spacer()
                Text("No saved chats yet")
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(model.chats) { chat in
                        row(chat)
                            .listRowBackground(tokens.colors.groupBackground)
                            .listRowSeparatorTint(tokens.colors.divider)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { model.deleteChat(chat.id) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(AppHeaderTheme.backgroundView())
        .confirmationDialog("Delete all saved chats?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { model.deleteAllChats() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI · GEMINI")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                    startPoint: .leading, endPoint: .trailing))
                Text("Chat History")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer(minLength: 8)
            if !model.chats.isEmpty {
                Button("Clear") { confirmClear = true }
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(tokens.colors.destructive)
                    .padding(.trailing, 8)
            }
            Button("Done") { dismiss() }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(accent)
        }
    }

    private func row(_ chat: GeminiSavedChat) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.openChat(chat.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("\(chat.promptCount) message\(chat.promptCount == 1 ? "" : "s") · "
                         + chat.updated.formatted(.relative(presentation: .named)))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                Spacer(minLength: 0)
                if chat.id == model.currentChatID {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(accent)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}