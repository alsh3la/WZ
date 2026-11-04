//
//  FreeAISettingsView.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  FreeAISettingsView.swift
//  Free.ai engine — settings sheet: API key (Keychain), model, temperature, translate target, system prompt.
//

import SwiftUI

struct FreeAISettingsView: View {
    @ObservedObject private var settings = FreeAISettings.shared
    @ObservedObject private var usage = FreeAIUsageTracker.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @Environment(\.dismiss) private var dismiss

    @State private var keyDraft = ""
    @State private var modelFilter = ""
    @State private var confirmResetPrompt = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                keySection
                usageSection
                modelSection
                behaviourSection
                promptSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppHeaderTheme.backgroundView())
        .confirmationDialog("Reset the system prompt to the default?", isPresented: $confirmResetPrompt,
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) { settings.resetSystemPrompt() }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            usage.refresh()
            if settings.hasKey && settings.availableModels.isEmpty { await settings.refreshModels() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI · FREE.AI")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                    startPoint: .leading, endPoint: .trailing))
                Text("Free.ai Settings")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer(minLength: 8)
            Button("Done") { dismiss() }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(accent)
        }
    }

    // MARK: API key

    private var keySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("API Key").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: settings.hasKey ? "checkmark.seal.fill" : "key.fill")
                            .foregroundColor(settings.hasKey ? .green : tokens.colors.textSecondary)
                        Text(settings.hasKey ? "Key saved in the Keychain on this device" : "No key yet")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }

                    SecureField("", text: $keyDraft,
                                prompt: Text(settings.hasKey ? "Paste a new key to replace it" : "Paste your sk-free-… key")
                                    .foregroundColor(tokens.colors.textSecondary))
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06)))

                    HStack {
                        Button {
                            settings.saveKey(keyDraft)
                            keyDraft = ""
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            // Give the engine a moment to store the key before asking for models.
                            Task {
                                try? await Task.sleep(nanoseconds: 300_000_000)
                                await settings.refreshModels()
                            }
                        } label: {
                            Text("Save Key")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                           ? accent.opacity(0.3) : accent))
                        }
                        .buttonStyle(.plain)
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if settings.hasKey {
                            Button("Remove", role: .destructive) { settings.removeKey() }
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.destructive)
                        }
                    }

                    if let url = URL(string: "https://free.ai/signup/") {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Text("Get a free key — 30K tokens a day")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(accent)
                        }
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Usage

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Usage Today").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(usage.requestsToday)")
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                        Text("requests from this app")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    Text("Free accounts get 30,000 tokens a day and 60 requests a minute. Token use and balance are on your free.ai account page — every API response reports the tokens it charged.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                    if let url = URL(string: "https://free.ai/account/") {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Text("Open your Free.ai account")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(accent)
                        }
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Model

    private var filteredModels: [FreeAIModel] {
        let q = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = settings.availableModels
        guard !q.isEmpty else { return Array(all.prefix(20)) }
        return Array(all.filter { $0.id.lowercased().contains(q) || ($0.name?.lowercased().contains(q) ?? false) }.prefix(40))
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Model").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Menu {
                            Section("Shortcuts") {
                                ForEach(FreeAISettings.presets, id: \.self) { name in
                                    Button(name) { settings.model = name }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(settings.model)
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(accent))
                        }

                        Spacer()

                        Button {
                            Task { await settings.refreshModels() }
                        } label: {
                            if settings.isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Refresh", systemImage: "arrow.clockwise")
                                    .font(tokens.typography.subtitle)
                                    .foregroundColor(settings.hasKey ? accent : tokens.colors.textSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!settings.hasKey || settings.isRefreshing)
                    }

                    TextField("", text: $settings.model,
                              prompt: Text("Or type a model id").foregroundColor(tokens.colors.textSecondary))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06)))

                    if !settings.availableModels.isEmpty {
                        Divider().background(tokens.colors.divider)

                        TextField("", text: $modelFilter,
                                  prompt: Text("Search \(settings.availableModels.count) models")
                                      .foregroundColor(tokens.colors.textSecondary))
                            .font(.system(size: 13))
                            .foregroundColor(tokens.colors.textPrimary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.06)))

                        VStack(spacing: 0) {
                            ForEach(filteredModels) { info in
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    settings.model = info.id
                                } label: {
                                    HStack {
                                        Text(info.id)
                                            .font(.system(size: 13, design: .monospaced))
                                            .foregroundColor(tokens.colors.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if info.id == settings.model {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(accent)
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text("“\(FreeAIEngine.defaultChatModel)” runs on Free.ai’s own GPUs and is the cheapest. Models like openai/… or anthropic/… cost more tokens.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Behaviour

    private var behaviourSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Behaviour").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Creativity")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Spacer()
                            Text(String(format: "%.1f", settings.temperature))
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(accent)
                        }
                        Slider(value: $settings.temperature, in: 0...1.5, step: 0.1)
                            .tint(accent)
                    }

                    Divider().background(tokens.colors.divider)

                    HStack {
                        Text("Translate to")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Spacer()
                        TextField("English", text: $settings.translateTarget)
                            .multilineTextAlignment(.trailing)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(accent)
                            .frame(maxWidth: 140)
                    }

                    Divider().background(tokens.colors.divider)

                    Toggle(isOn: $settings.sendDocumentByDefault) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Send attached document")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("Includes the attached file’s text with every message.")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                    }
                    .tint(accent)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: System prompt

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("System Prompt").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $settings.systemPrompt)
                        .scrollContentBackground(.hidden)
                        .font(.system(size: 13))
                        .foregroundColor(tokens.colors.textPrimary)
                        .frame(minHeight: 120)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06)))

                    HStack {
                        Text("Sent first with every chat.")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                        Spacer()
                        Button("Reset", role: .destructive) { confirmResetPrompt = true }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }
}