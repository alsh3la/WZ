//
//  LyricsCorrectorHostView.swift
//  Wz
//
//  Hosts the Lyrics Timestamp Corrector flow (Upload -> Player)
//  so it can be dropped into the "Menu" tab of MainAppView.
//
//  Built on the app's design system: AppHeaderTheme eyebrow + heavy rounded
//  title, Menu tokens, Accent Theme and the shared screen background.
//  A pill jumps into the UIKit-based LRCEditorViewController ("Pro Editor
//  Workspace"); a nav-bar button on that screen brings you back.
//
//  NEW: "Transcribe" pill (iOS 26+) -> pick an MP3, run SpeechAnalyzer,
//  and load the timed result straight into the Player.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

private func tr(_ lang: AppLanguage, _ en: String, _ ar: String) -> String {
    lang == .ar ? ar : en
}

struct LyricsCorrectorHostView: View {
    @StateObject private var audioManager = AudioManager()
    @State private var lyrics: [LyricLine] = []
    @State private var songTitle: String = ""
    @State private var artistName: String = ""
    @State private var showPlayer: Bool = false
    @State private var showTranscribe: Bool = false
    /// Bumped whenever lyrics are replaced from outside PlayerView so it rebuilds its capture state.
    @State private var reloadToken = UUID()

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    /// Re-renders live when the Accent Theme changes.
    @ObservedObject private var themeManager = AccentThemeManager.shared

    /// Which top-level workspace is currently visible. Backed by the shared
    /// `AppWorkspace` switcher defined in Theme.swift.
    @AppStorage("lc_active_workspace") private var workspaceRaw: String = AppWorkspace.corrector.rawValue

    private var activeWorkspace: Binding<AppWorkspace> {
        Binding(
            get: { AppWorkspace(rawValue: workspaceRaw) ?? .corrector },
            set: { workspaceRaw = $0.rawValue }
        )
    }

    /// Persisted app language (Arabic/English), stored as a raw string since
    /// AppStorage doesn't support enums directly.
    @AppStorage("lc_app_language") private var languageRaw: String = AppLanguage.ar.rawValue

    private var languageBinding: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage(rawValue: languageRaw) ?? .ar },
            set: { languageRaw = $0.rawValue }
        )
    }

    private var theme: AccentTheme { themeManager.current }
    private var language: AppLanguage { languageBinding.wrappedValue }

    var body: some View {
        Group {
            switch activeWorkspace.wrappedValue {
            case .corrector:
                VStack(alignment: .leading, spacing: 0) {
                    header
                    correctorFlow
                }
                .menuScreenBackground(image: settingsStore.backgroundImage)
            case .proEditor:
                LRCEditorRepresentable(
                    loadedLyrics: lyrics.map { LRCLoadedLine(time: $0.time.map { Double($0) }, text: $0.text) }
                ) {
                    activeWorkspace.wrappedValue = .corrector
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.layoutDirection, language.layoutDirection)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showTranscribe) {
            TranscribeSheet(
                language: language,
                initialURL: audioManager.loadedURL
            ) { url, lines in
                applyTranscription(url: url, lines: lines)
            }
            .environment(\.layoutDirection, language.layoutDirection)
        }
    }

    // MARK: Header

    private var eyebrowText: String {
        if showPlayer, !artistName.isEmpty { return artistName.uppercased() }
        return L.t("eyebrow_corrector", language)
    }

    private var titleText: String {
        showPlayer ? songTitle : L.t("upload_title", language)
    }

    /// Eyebrow + heavy rounded title (same as Menu / Settings) with the pills above it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                workspaceToggleButton
                transcribeButton
                Spacer(minLength: 0)
                languageToggleButton
            }

            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText(eyebrowText)
                    .lineLimit(1)
                Text(titleText)
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
        }
        .padding(.horizontal, tokens.spacing.horizontalPadding)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func pill(icon: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(theme.soft)
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(tokens.colors.groupBackground))
        .overlay(Capsule().stroke(tokens.colors.divider, lineWidth: 1))
    }

    /// Jumps into the Pro Editor.
    private var workspaceToggleButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            activeWorkspace.wrappedValue = .proEditor
        } label: {
            pill(icon: "chevron.left.slash.chevron.right", title: AppWorkspace.proEditor.label)
        }
        .buttonStyle(.plain)
    }

    /// Opens the auto-transcribe sheet (on-device SpeechAnalyzer or AssemblyAI).
    private var transcribeButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showTranscribe = true
        } label: {
            pill(icon: "waveform.badge.mic", title: tr(language, "Transcribe", "تفريغ"))
        }
        .buttonStyle(.plain)
    }

    private var languageToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                languageBinding.wrappedValue = language == .ar ? .en : .ar
            }
        } label: {
            pill(icon: "globe", title: language.toggleLabel)
        }
        .buttonStyle(.plain)
    }

    // MARK: Flow

    @ViewBuilder
    private var correctorFlow: some View {
        if showPlayer {
            PlayerView(
                audioManager: audioManager,
                lyrics: $lyrics,
                songTitle: songTitle,
                artistName: artistName,
                showPlayer: $showPlayer,
                language: languageBinding
            )
            .id(reloadToken)
        } else {
            UploadView(
                audioManager: audioManager,
                lyrics: $lyrics,
                songTitle: $songTitle,
                artistName: $artistName,
                showPlayer: $showPlayer,
                language: languageBinding
            )
        }
    }

    // MARK: Transcription

    /// Loads the audio + transcribed lines into the Player.
    private func applyTranscription(url: URL, lines: [TranscribedLine]) {
        let sameSong = showPlayer && audioManager.loadedURL == url

        audioManager.loadAudio(from: url)
        lyrics = lines.map {
            LyricLine(time: $0.start, text: $0.text, hasOriginalTime: true)
        }
        if !sameSong || songTitle.isEmpty {
            songTitle = url.deletingPathExtension().lastPathComponent
            artistName = ""
        }
        reloadToken = UUID()
        showTranscribe = false
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.easeInOut(duration: 0.3)) {
            showPlayer = true
        }
    }
}

// MARK: - Transcribe sheet

private struct TranscribeSheet: View {
    let language: AppLanguage
    let initialURL: URL?
    let onDone: (URL, [TranscribedLine]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var themeManager = AccentThemeManager.shared
    @StateObject private var model = TranscribeModel()

    @State private var url: URL?
    @State private var localeID: String
    @State private var showImporter = false
    @State private var showLibrary = false
    @State private var pickError = ""

    @AppStorage("lc_transcribe_engine") private var engineRaw: String = TranscribeEngine.onDevice.rawValue
    @AppStorage("lc_aai_delete_after") private var deleteCloudCopy: Bool = true
    @State private var showAccount = false
    @State private var hasCloudKey = AssemblyAIKeyStore.load() != nil

    private static let locales: [(id: String, name: String)] = [
        ("ar-SA", "العربية"),
        ("en-US", "English (US)"),
        ("en-GB", "English (UK)"),
        ("fr-FR", "Français"),
        ("es-ES", "Español"),
        ("de-DE", "Deutsch"),
        ("tr-TR", "Türkçe"),
    ]

    private var onDeviceAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// On-device needs iOS 26; fall back to the cloud engine otherwise.
    private var engine: TranscribeEngine {
        guard onDeviceAvailable else { return .assemblyAI }
        return TranscribeEngine(rawValue: engineRaw) ?? .onDevice
    }

    private var theme: AccentTheme { themeManager.current }
    private var localeName: String {
        Self.locales.first { $0.id == localeID }?.name ?? localeID
    }

    init(language: AppLanguage, initialURL: URL?, onDone: @escaping (URL, [TranscribedLine]) -> Void) {
        self.language = language
        self.initialURL = initialURL
        self.onDone = onDone
        _url = State(initialValue: initialURL)
        _localeID = State(initialValue: language == .ar ? "ar-SA" : "en-US")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    Text(engine == .onDevice
                         ? tr(language,
                              "Pick a song. On-device speech recognition writes the lyrics and timestamps for you.",
                              "اختر أغنية، والتعرف الصوتي على الجهاز يكتب الكلمات مع التوقيت")
                         : tr(language,
                              "Pick a song. AssemblyAI transcribes it in the cloud and returns lyrics with timestamps.",
                              "اختر أغنية، وAssemblyAI يفرّغها عبر السحابة ويعيد الكلمات مع التوقيت"))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(.horizontal, 4)

                    fileSection
                    engineSection
                    languageSection
                    runButton
                    statusView
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(tr(language, "Transcribe", "تفريغ"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("cancel", language)) {
                        model.cancel()
                        dismiss()
                    }
                    .foregroundColor(theme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(theme.accent)
        .interactiveDismissDisabled(model.running)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [UTType.audio],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .sheet(isPresented: $showLibrary) {
            LibraryAudioPicker(language: language) { picked in
                url = picked
                pickError = ""
            }
        }
        .sheet(isPresented: $showAccount, onDismiss: {
            hasCloudKey = AssemblyAIKeyStore.load() != nil
            if hasCloudKey { pickError = "" }
        }) {
            AssemblyAIAccountView(language: language)
        }
    }

    // MARK: Sections

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("section_file", language)).menuSectionHeaderStyle()

            MenuGroupedSection {
                Button { showImporter = true } label: {
                    HStack(spacing: 12) {
                        iconTile(url == nil ? "doc.badge.plus" : "music.note")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url?.lastPathComponent ?? L.t("no_file_chosen", language))
                                .font(tokens.typography.title)
                                .foregroundColor(url == nil ? tokens.colors.textSecondary : tokens.colors.textPrimary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(L.t("choose_file", language))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(theme.accent))
                    }
                    .padding(tokens.spacing.cardPadding)
                }
                .buttonStyle(PressableRowStyle())
                .disabled(model.running)

                tokens.colors.divider.frame(height: 0.5)

                Button { showLibrary = true } label: {
                    HStack(spacing: 12) {
                        iconTile("internaldrive")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L.t("internal_storage", language))
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                                .lineLimit(1)
                            Text(L.t("internal_storage_sub", language))
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    .padding(tokens.spacing.cardPadding)
                }
                .buttonStyle(PressableRowStyle())
                .disabled(model.running)
            }
        }
    }

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(language, "Engine", "المحرّك")).menuSectionHeaderStyle()

            MenuGroupedSection {
                if onDeviceAvailable {
                    engineRow(.onDevice,
                              icon: "iphone",
                              title: tr(language, "On-device", "على الجهاز"),
                              subtitle: tr(language, "Private, works offline", "خاص ويعمل بدون إنترنت"))
                    tokens.colors.divider.frame(height: 0.5)
                }
                engineRow(.assemblyAI,
                          icon: "cloud",
                          title: "AssemblyAI",
                          subtitle: tr(language, "Cloud, needs an API key", "سحابي ويتطلب مفتاح API"))

                if engine == .assemblyAI {
                    tokens.colors.divider.frame(height: 0.5)

                    Button { showAccount = true } label: {
                        HStack(spacing: 12) {
                            iconTile("key")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hasCloudKey
                                     ? tr(language, "API key saved", "تم حفظ المفتاح")
                                     : tr(language, "Add API key", "إضافة مفتاح API"))
                                    .font(tokens.typography.title)
                                    .foregroundColor(hasCloudKey ? tokens.colors.textPrimary : tokens.colors.destructive)
                                Text(tr(language, "Key, recent transcripts, dashboard", "المفتاح والتفريغات الأخيرة ولوحة التحكم"))
                                    .font(tokens.typography.subtitle)
                                    .foregroundColor(tokens.colors.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                        .padding(tokens.spacing.cardPadding)
                    }
                    .buttonStyle(PressableRowStyle())
                    .disabled(model.running)

                    tokens.colors.divider.frame(height: 0.5)

                    Toggle(isOn: $deleteCloudCopy) {
                        HStack(spacing: 12) {
                            iconTile("trash")
                            Text(tr(language, "Delete from AssemblyAI after", "الحذف من AssemblyAI بعد الانتهاء"))
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                        }
                    }
                    .tint(theme.accent)
                    .padding(tokens.spacing.cardPadding)
                    .disabled(model.running)
                }
            }
        }
    }

    private func engineRow(_ e: TranscribeEngine, icon: String, title: String, subtitle: String) -> some View {
        Button { engineRaw = e.rawValue } label: {
            HStack(spacing: 12) {
                iconTile(icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(tokens.typography.title)
                        .foregroundColor(tokens.colors.textPrimary)
                    Text(subtitle)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if engine == e {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(theme.accent)
                }
            }
            .padding(tokens.spacing.cardPadding)
        }
        .buttonStyle(PressableRowStyle())
        .disabled(model.running)
    }

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(language, "Song language", "لغة الأغنية")).menuSectionHeaderStyle()

            MenuGroupedSection {
                Menu {
                    ForEach(Self.locales, id: \.id) { loc in
                        Button(loc.name) { localeID = loc.id }
                    }
                } label: {
                    HStack(spacing: 12) {
                        iconTile("globe")
                        Text(localeName)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    .padding(tokens.spacing.cardPadding)
                    .contentShape(Rectangle())
                }
                .disabled(model.running)
            }
        }
    }

    private var runButton: some View {
        Button {
            guard let src = url else {
                pickError = L.t("error_choose_mp3", language)
                return
            }
            pickError = ""
            if engine == .assemblyAI, AssemblyAIKeyStore.load() == nil {
                hasCloudKey = false
                pickError = tr(language, "Add your AssemblyAI API key first", "أضف مفتاح AssemblyAI أولًا")
                showAccount = true
                return
            }
            model.start(url: src, localeID: localeID, engine: engine, deleteCloudCopy: deleteCloudCopy) { lines in
                onDone(src, lines)
            }
        } label: {
            HStack(spacing: 8) {
                if model.running { ProgressView().tint(.white) }
                Text(model.running
                     ? tr(language, "Transcribing…", "جارٍ التفريغ…")
                     : tr(language, "Transcribe & Load", "تفريغ وتحميل"))
            }
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [theme.fab, theme.accent],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .shadow(color: theme.accent.opacity(0.35), radius: 14, y: 6)
        }
        .buttonStyle(PressStyle())
        .disabled(model.running)
        .opacity(model.running ? 0.7 : 1)
    }

    @ViewBuilder
    private var statusView: some View {
        if let stage = model.stage {
            Text(stageText(stage))
                .font(tokens.typography.subtitle.weight(.semibold))
                .foregroundColor(theme.soft)
                .padding(.horizontal, 4)
        }
        if !pickError.isEmpty {
            Text(pickError)
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.destructive)
                .padding(.horizontal, 4)
        }
        if let err = model.error {
            Text(errorText(err))
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.destructive)
                .padding(.horizontal, 4)
        }
    }

    // MARK: Helpers

    private func stageText(_ stage: TranscribeStage) -> String {
        switch stage {
        case .preparing:
            return tr(language, "Preparing…", "جارٍ التحضير…")
        case .downloadingModel:
            return tr(language, "Downloading speech model…", "جارٍ تنزيل نموذج الصوت…")
        case .uploading:
            return tr(language, "Uploading audio…", "جارٍ رفع الصوت…")
        case .cloudProcessing:
            return tr(language, "AssemblyAI is transcribing…", "AssemblyAI يفرّغ الصوت…")
        case .analyzing(let n):
            return n == 0
                ? tr(language, "Analyzing audio…", "جارٍ تحليل الصوت…")
                : tr(language, "Analyzing audio… \(n) words", "جارٍ تحليل الصوت… \(n) كلمة")
        }
    }

    private func errorText(_ error: Error) -> String {
        if let e = error as? TranscribeError {
            switch e {
            case .unsupportedLocale:
                return tr(language, "This language isn't supported on-device", "هذه اللغة غير مدعومة على الجهاز")
            case .unavailable:
                return tr(language, "Requires iOS 26 or later", "يتطلب iOS 26 أو أحدث")
            case .empty:
                return tr(language, "No speech was recognised", "لم يتم التعرف على أي كلام")
            case .noAPIKey:
                return tr(language, "Add your AssemblyAI API key first", "أضف مفتاح AssemblyAI أولًا")
            case .cloud(let m):
                return m
            }
        }
        return error.localizedDescription
    }

    private func iconTile(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(theme.soft)
            .frame(width: 40, height: 40)
            .background(theme.tile, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let picked = urls.first else { return }
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(picked.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: picked, to: dest)
                url = dest
                pickError = ""
            } catch {
                pickError = L.t("error_copy_failed", language) + error.localizedDescription
            }
        case .failure(let error):
            pickError = error.localizedDescription
        }
    }
}

/// UIKit bridge so `LRCEditorViewController` can be dropped into this
/// SwiftUI flow. Wrapped in a `UINavigationController` so its `title`
/// ("Pro Editor Workspace") renders as a nav bar, with a leading button
/// that switches back to the Corrector flow.
private struct LRCEditorRepresentable: UIViewControllerRepresentable {
    var loadedLyrics: [LRCLoadedLine]
    var onSwitchToCorrector: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let editor = LRCEditorViewController()
        editor.loadedLyrics = loadedLyrics
        let nav = UINavigationController(rootViewController: editor)
        nav.navigationBar.prefersLargeTitles = false

        editor.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: AppWorkspace.corrector.label,
            style: .plain,
            target: context.coordinator,
            action: #selector(Coordinator.switchTapped)
        )
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        (uiViewController.viewControllers.first as? LRCEditorViewController)?.loadedLyrics = loadedLyrics
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwitchToCorrector: onSwitchToCorrector)
    }

    final class Coordinator: NSObject {
        private let onSwitchToCorrector: () -> Void

        init(onSwitchToCorrector: @escaping () -> Void) {
            self.onSwitchToCorrector = onSwitchToCorrector
        }

        @objc func switchTapped() {
            onSwitchToCorrector()
        }
    }
}
