//
//  GeminiSettingsView.swift
//  Gemini engine — settings sheet: API key (Keychain), model, temperature, thinking, document + tools.
//

import SwiftUI

struct GeminiSettingsView: View {
    @ObservedObject private var settings = GeminiSettings.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var usage = GeminiUsage.shared
    @Environment(\.menuTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @AppStorage(GeminiChatModel.toolsKey) private var toolsEnabled = true
    @AppStorage(GeminiRules.enabledKey) private var rulesEnabled = true
    @State private var rulesTarget: LibraryEditorTarget?
    @State private var confirmResetRules = false

    @State private var keyDraft = ""

    private var accent: Color { accentManager.current.accent }

    private let presets = ["gemini-flash-latest", "gemini-flash-lite-latest", "gemini-pro-latest"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                keySection
                usageSection
                modelSection
                LiveIntelligenceSettingsSection()
                behaviourSection
                toolsSection
                rulesSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(AppHeaderTheme.backgroundView())
        .modifier(LibraryTextEditorCover(target: $rulesTarget, onDismiss: {}))
        .confirmationDialog("Reset the rules file to the defaults?", isPresented: $confirmResetRules, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { GeminiRules.reset() }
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
                Text("AI · GEMINI")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                    startPoint: .leading, endPoint: .trailing))
                Text("Gemini Settings")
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
                                prompt: Text(settings.hasKey ? "Paste a new key to replace it" : "Paste your API key")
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
                            Task { await settings.refreshModels() }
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

                    if let url = URL(string: "https://aistudio.google.com/apikey") {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Text("Get a free key from Google AI Studio")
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

    private func compact(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1_000 ? String(format: "%.1fK", Double(n) / 1_000)
            : "\(n)"
    }

    private var usageSection: some View {
        let day = usage.today
        return VStack(alignment: .leading, spacing: 6) {
            Text("Usage Today").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(day.requests)")
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                        Text(usage.dailyRequestLimit > 0 ? "of \(usage.dailyRequestLimit) requests" : "requests")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                        Spacer()
                        if let left = usage.remaining {
                            Text("\(left) left")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(left == 0 ? tokens.colors.destructive : accent)
                        }
                    }

                    if let fraction = usage.fraction {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule()
                                    .fill(fraction >= 0.9 ? tokens.colors.destructive : accent)
                                    .frame(width: max(6, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 8)
                    }

                    HStack {
                        usageStat("Input", compact(day.promptTokens))
                        usageStat("Output", compact(day.outputTokens))
                        usageStat("Last min", "\(usage.requestsInLastMinute)"
                                  + (usage.perMinuteLimit > 0 ? "/\(usage.perMinuteLimit)" : ""))
                        usageStat("Limit hits", "\(day.limitHits)")
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                        Text("Resets in")
                        Text(usage.nextReset, style: .relative)
                        Text("(midnight Pacific)")
                    }
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)

                    Divider().background(tokens.colors.divider)

                    limitField("Daily request limit", value: $usage.dailyRequestLimit)
                    limitField("Per-minute limit", value: $usage.perMinuteLimit)

                    Text("Counts only what this app sends — other apps on the same key aren’t included. Google’s free-tier limits differ per model and change over time, so enter the numbers shown in AI Studio (0 = just count).")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)

                    HStack {
                        if let url = URL(string: "https://aistudio.google.com/usage") {
                            Link(destination: url) {
                                HStack(spacing: 5) {
                                    Text("See your real limits in AI Studio")
                                    Image(systemName: "arrow.up.right")
                                }
                                .font(tokens.typography.subtitle)
                                .foregroundColor(accent)
                            }
                        }
                        Spacer()
                        Button("Reset count", role: .destructive) { usage.resetToday() }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private func usageStat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func limitField(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title)
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
            Spacer()
            TextField("0", value: value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(accent)
                .frame(maxWidth: 90)
        }
    }

    // MARK: Model

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Model").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Menu {
                            Section("Shortcuts") {
                                ForEach(presets, id: \.self) { name in
                                    Button(name) { settings.model = name }
                                }
                            }
                            if !settings.availableModels.isEmpty {
                                Section("Your key can use") {
                                    ForEach(settings.availableModels) { info in
                                        Button(info.shortName) { settings.model = info.shortName }
                                    }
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
                            if settings.loadingModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Refresh", systemImage: "arrow.clockwise")
                                    .font(tokens.typography.subtitle)
                                    .foregroundColor(settings.hasKey ? accent : tokens.colors.textSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!settings.hasKey || settings.loadingModels)
                    }

                    TextField("", text: $settings.model,
                              prompt: Text("Or type a model name").foregroundColor(tokens.colors.textSecondary))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06)))

                    if let error = settings.modelsError {
                        Text(error)
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    } else if !settings.availableModels.isEmpty {
                        Text("\(settings.availableModels.count) chat models available")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Behaviour

    private var thinkingBinding: Binding<Int> {
        Binding(get: { settings.thinkingBudget ?? -1 },
                set: { settings.thinkingBudget = $0 < 0 ? nil : $0 })
    }

    private var behaviourSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Behavior").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Creativity")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Spacer()
                            Text(String(format: "%.1f", settings.temperature))
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                        Slider(value: $settings.temperature, in: 0...2, step: 0.1)
                            .tint(accent)
                    }

                    Divider().background(tokens.colors.divider)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Thinking")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Picker("Thinking", selection: thinkingBinding) {
                            Text("Auto").tag(-1)
                            Text("Off").tag(0)
                            Text("Light").tag(1024)
                            Text("Deep").tag(8192)
                        }
                        .pickerStyle(.segmented)
                        Text("Off is faster and cheaper, but Pro models don’t allow it — pick Auto if you get a request error.")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }

                    Divider().background(tokens.colors.divider)

                    Toggle(isOn: $settings.sendDocumentByDefault) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Send attached document")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("Include the attachment’s text with every message")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                    }
                    .tint(accent)

                    Divider().background(tokens.colors.divider)

                    HStack {
                        Text("Translate to")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Spacer()
                        TextField("", text: $settings.translateTarget,
                                  prompt: Text("English").foregroundColor(tokens.colors.textSecondary))
                            .multilineTextAlignment(.trailing)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(accent)
                            .frame(maxWidth: 160)
                            .autocorrectionDisabled()
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Rules

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rules").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $rulesEnabled) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Use my rules file")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("Documents/Gemini Rules.md is added to every request")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                    }
                    .tint(accent)

                    HStack(spacing: 10) {
                        Button {
                            GeminiRules.ensureFile()
                            rulesTarget = LibraryEditorTarget(url: GeminiRules.url)
                        } label: {
                            Label("Edit Rules", systemImage: "square.and.pencil")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(accent))
                        }
                        .buttonStyle(.plain)

                        Button("Reset to defaults", role: .destructive) { confirmResetRules = true }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    }

                    Text("Plain text, one rule per line. Changes apply from your next message. Rules guide the model but can’t unlock anything: saving a file still needs your tap.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tools").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $toolsEnabled) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Let Gemini read my Documents")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("List folders, read files, fix subtitle timing, save text files (you confirm)")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                    }
                    .tint(accent)

                    Text("Limited to the Documents folder. Saving a file always waits for your tap. Anything it reads is sent to Google as part of the conversation.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }
}
