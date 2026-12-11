//
//  LiveIntelligenceSettingsSection.swift
//  UI — the "Live Intelligence" and "AI Provider" sections inside Gemini Settings.
//

import SwiftUI

struct LiveIntelligenceSettingsSection: View {
    @ObservedObject private var intel = IntelligenceSettings.shared
    @ObservedObject private var providers = AIProviderManager.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens

    @State private var searchesToday = 0
    @State private var cacheCount = 0
    @State private var openAIKey = ""
    @State private var claudeKey = ""
    @AppStorage(OpenAIProvider.modelKey) private var openAIModel = ""
    @AppStorage(ClaudeProvider.modelKey) private var claudeModel = ""

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
            intelligenceSection
            cacheSection
            providerSection
        }
        .task { await refresh() }
    }

    private func refresh() async {
        searchesToday = await SearchQuotaTracker.shared.used()
        cacheCount = await IntelligenceCache.shared.count()
        await providers.refreshAvailability()
    }

    // MARK: Live Intelligence

    private var intelligenceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Live Intelligence").menuSectionHeaderStyle()
            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Default mode", selection: $intel.mode) {
                        ForEach(IntelligenceMode.allCases) { Text($0.shortTitle).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    caption(intel.mode.explanation)

                    Divider().background(tokens.colors.divider)

                    toggle("Free plan only", "Uses only free services. Paid AI providers and paid search models stay off.", $intel.freePlanOnly)
                    Divider().background(tokens.colors.divider)
                    webSearchSettings
                    Divider().background(tokens.colors.divider)

                    toggle("Google Search grounding", intel.useWebSearch
                           ? "Backup search through Gemini, used only when the browser finds fewer than two readable pages."
                           : "Searches Google through Gemini when a question needs current information.", $intel.groundingEnabled)

                    if intel.groundingEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Search model").font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                            Picker("Search model", selection: $intel.groundingModel) {
                                ForEach(IntelligenceSettings.freeGroundingModels, id: \.self) { Text($0).tag($0) }
                                if !IntelligenceSettings.freeGroundingModels.contains(intel.groundingModel) {
                                    Text(intel.groundingModel).tag(intel.groundingModel)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(accent)
                            caption("Google Search grounding is free only on Gemini 2.5 Flash and Flash-Lite, up to 500 searches a day between them. On Gemini 3 and newer it is a paid feature. Your chat model is not affected.")
                        }
                        Stepper(value: $intel.dailySearchBudget, in: 10...500, step: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Daily search limit: \(intel.dailySearchBudget)")
                                    .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                                Text("\(searchesToday) used today · resets at midnight Pacific")
                                    .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
                            }
                        }
                    }

                    toggle("Free backup sources", "GitHub releases and official docs for version questions; Wikipedia, Hacker News and news/Apple/Swift RSS feeds as a last resort.", $intel.useFreeSources)
                    toggle("Read source pages", "Opens the top sources to check publication dates and content. Respects robots.txt.", $intel.readSourcePages)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Web search (Grim's browser)

    private var webSearchSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            toggle("Search the web with Grim’s browser",
                   "Searches, opens the top results and reads them, then answers with citations. Free, no API key.",
                   $intel.useWebSearch)
            if intel.useWebSearch {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Search engine").font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                    Picker("Search engine", selection: $intel.searchEngine) {
                        ForEach(WebSearchEngine.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if !intel.searchEngine.allowsBackgroundReading {
                        caption("\(intel.searchEngine.title) doesn’t allow automated reading of its results (robots.txt), so it’s used only when the browser is shown. In the background, DuckDuckGo is used instead. Consent pages and CAPTCHAs are never clicked through.")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("While it reads").font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                    Picker("While it reads", selection: $intel.browsingVisibility) {
                        ForEach(BrowsingVisibility.allCases) { Text($0 == .visible ? "Show browser" : "Background").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    caption(intel.browsingVisibility == .visible
                            ? "The research browser appears in the chat so you can watch it search and read, and stop it."
                            : "Pages are read quietly with images and video blocked, which is faster and uses less data.")
                }
                Stepper(value: $intel.pagesToRead, in: 1...8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pages to read: \(intel.pagesToRead)")
                            .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        Text("More pages give better cross-checking but take longer.")
                            .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Home location").font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                TextField("e.g. Manama, Bahrain", text: $intel.defaultLocation)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                caption("Used for weather and time questions that don’t name a place. Weather comes from Open-Meteo (free, no key).")
            }
        }
    }

    // MARK: Cache

    private var cacheSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Source Cache").menuSectionHeaderStyle()
            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(InformationCategory.allCases.filter { $0 != .conversational && $0 != .localTime }) { category in
                        Stepper(value: lifetimeBinding(category), in: CachePolicy.range(for: category),
                                step: Self.step(for: category)) {
                            HStack {
                                Text(category.title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                                Spacer()
                                Text(Self.duration(intel.cachePolicy.lifetime(for: category)))
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(tokens.colors.textSecondary)
                            }
                        }
                    }
                    caption("Expired results are never shown as current. If a refresh fails, an expired result is shown only with a warning.")
                    HStack {
                        Button("Reset times") { intel.resetCachePolicy() }
                            .font(tokens.typography.subtitle).foregroundColor(accent)
                        Spacer()
                        Button("Clear \(cacheCount) cached results", role: .destructive) {
                            Task {
                                await LiveIntelligenceEngine.shared.clearCache()
                                cacheCount = 0
                            }
                        }
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.destructive)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private func lifetimeBinding(_ c: InformationCategory) -> Binding<TimeInterval> {
        Binding(get: { intel.cachePolicy.lifetime(for: c) },
                set: { var p = intel.cachePolicy; p.set($0, for: c); intel.cachePolicy = p })
    }

    private static func step(for c: InformationCategory) -> TimeInterval {
        switch c {
        case .breakingNews, .prices, .weather: return 300
        case .softwareVersions, .technicalDocs, .websiteInfo: return 3600
        default: return 6 * 3600
        }
    }

    private static func duration(_ t: TimeInterval) -> String {
        if t < 3600 { return "\(Int(t / 60)) min" }
        if t < 86_400 { return "\(Int(t / 3600)) h" }
        return "\(Int(t / 86_400)) d"
    }

    // MARK: Provider

    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI Provider").menuSectionHeaderStyle()
            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(AIProviderID.allCases) { id in
                        Button {
                            providers.selectedID = id
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: providers.selectedID == id ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(providers.selectedID == id ? accent : tokens.colors.textSecondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(id.displayName).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                                        if !id.hasFreeTier {
                                            Text("PAID API")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundColor(tokens.colors.textSecondary)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
                                        }
                                    }
                                    Text(providers.availability[id]?.explanation ?? "Checking…")
                                        .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    caption("Search and verification work the same for every provider. If the chosen one isn’t available, Gemini answers and the answer says so. Reading your Documents needs Gemini.")

                    if !intel.freePlanOnly {
                        Divider().background(tokens.colors.divider)
                        keyField("OpenAI API key", text: $openAIKey, provider: .openAI)
                        modelField("OpenAI model id", text: $openAIModel)
                        keyField("Anthropic API key", text: $claudeKey, provider: .anthropic)
                        modelField("Claude model id", text: $claudeModel)
                        caption("Keys are stored in the Keychain on this device only. For shared builds, use a backend proxy instead (see LIVE_INTELLIGENCE.md).")
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private func keyField(_ title: String, text: Binding<String>, provider: APIKeyManager.Provider) -> some View {
        HStack(spacing: 8) {
            SecureField("", text: text, prompt: Text(APIKeyManager.hasKey(for: provider) ? "\(title) saved" : title)
                .foregroundColor(tokens.colors.textSecondary))
                .font(.system(size: 13, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                if APIKeyManager.setKey(text.wrappedValue, for: provider) { text.wrappedValue = "" }
                Task { await providers.refreshAvailability() }
            }
            .font(tokens.typography.subtitle).foregroundColor(accent)
            .disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            if APIKeyManager.hasKey(for: provider) {
                Button("Remove", role: .destructive) {
                    APIKeyManager.removeKey(for: provider)
                    Task { await providers.refreshAvailability() }
                }
                .font(tokens.typography.subtitle).foregroundColor(tokens.colors.destructive)
            }
        }
    }

    private func modelField(_ title: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(title).foregroundColor(tokens.colors.textSecondary))
            .font(.system(size: 13, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { Task { await providers.refreshAvailability() } }
    }

    // MARK: Bits

    private func toggle(_ title: String, _ subtitle: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(subtitle).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            }
        }
        .tint(accent)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
