//
//  UploadView.swift
//  Grim
//
//  Step 1 of the Lyrics Corrector: pick the song, paste the lyrics, load.
//  Built on the app's own design system (Menu tokens, AppHeaderTheme, Accent Theme).
//  The screen header (back, title, language, Pro Editor) lives in LyricsCorrectorHostView.
//

import SwiftUI
import UniformTypeIdentifiers

struct UploadView: View {
    @ObservedObject var audioManager: AudioManager
    @Binding var lyrics: [LyricLine]
    @Binding var songTitle: String
    @Binding var artistName: String
    @Binding var showPlayer: Bool
    @Binding var language: AppLanguage

    @Environment(\.menuTokens) private var tokens
    /// Re-renders live when the Accent Theme changes.
    @ObservedObject private var themeManager = AccentThemeManager.shared

    @State private var mp3FileName = ""
    @State private var hasFile = false
    @State private var lyricsText = ""
    @State private var titleText = ""
    @State private var artistText = ""
    @State private var hint = ""
    @State private var showFilePicker = false
    @State private var audioFileURL: URL?
    @State private var lineCount = 0
    @State private var stampedCount = 0
    @State private var fixMessage = ""
    @State private var showStoragePicker = false
    
    private var theme: AccentTheme { themeManager.current }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                Text(L.t("upload_subtitle", language))
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .padding(.horizontal, 4)

                fileSection
                lyricsSection
                detailsSection
                loadButton

                if !hint.isEmpty {
                    Text(hint)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.destructive)
                        .padding(.horizontal, 4)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [UTType.audio],
            allowsMultipleSelection: false
        ) { result in
            handleFilePicker(result)
        }
        .sheet(isPresented: $showStoragePicker) {
            LibraryAudioPicker(language: language) { url in
                // Already inside the app sandbox: no copy / security scope needed.
                audioFileURL = url
                mp3FileName = url.lastPathComponent
                hasFile = true
                hint = ""
                if titleText.isEmpty {
                    titleText = url.deletingPathExtension().lastPathComponent
                }
            }
        }
        .onChange(of: lyricsText) { _, _ in updateSummary() }
        }

    // MARK: Song file

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("section_file", language)).menuSectionHeaderStyle()

            MenuGroupedSection {
                Button { showFilePicker = true } label: {
                    HStack(spacing: 12) {
                        iconTile(hasFile ? "music.note" : "doc.badge.plus")

                        VStack(alignment: .leading, spacing: 2) {
                            Text(hasFile ? mp3FileName : L.t("no_file_chosen", language))
                                .font(tokens.typography.title)
                                .foregroundColor(hasFile ? tokens.colors.textPrimary : tokens.colors.textSecondary)
                                .lineLimit(1)
                            Text(L.t("step1_title", language))
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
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
                
                tokens.colors.divider.frame(height: 0.5)

                    Button { showStoragePicker = true } label: {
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
                }
        }
    }

    // MARK: Lyrics

    private var lyricsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("section_lyrics", language)).menuSectionHeaderStyle()

            MenuGroupedSection {
                ZStack(alignment: .topLeading) {
                    if lyricsText.isEmpty {
                        Text(L.t("lyrics_placeholder", language))
                            .font(.system(size: 14))
                            .foregroundColor(tokens.colors.textSecondary.opacity(0.7))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $lyricsText)
                        .font(.system(size: 14))
                        .foregroundColor(tokens.colors.textPrimary)
                        .tint(theme.accent)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .frame(minHeight: 200)
                }

                tokens.colors.divider.frame(height: 0.5)

                HStack(spacing: 12) {
                    Text(lyricsText.isEmpty
                         ? L.t("step2_title", language)
                         : String(format: L.t("detected_lines", language), lineCount, stampedCount))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(lyricsText.isEmpty ? 3 : 1)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: lyricsText.isEmpty)
                    Spacer(minLength: 0)
                    if lyricsText.isEmpty {
                        pillButton(L.t("paste", language)) {
                            if let clip = UIPasteboard.general.string { lyricsText = clip }
                        }
                    } else {
                        pillButton(L.t("clear", language)) { lyricsText = "" }
                    }
                }
                .padding(.horizontal, tokens.spacing.cardPadding)
                .padding(.vertical, 10)

                if !lyricsText.isEmpty || hasFile {
                    tokens.colors.divider.frame(height: 0.5)

                    HStack(spacing: 8) {
                        if !lyricsText.isEmpty {
                            pillButton(L.t("fix_timestamps", language), icon: "wand.and.stars") { fixTimestamps() }

                            Menu {
                                ForEach(TimestampStyle.allCases) { style in
                                    Button(style.example) { convertTimestamps(to: style) }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .semibold))
                                    Text(L.t("convert", language))
                                }
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundColor(theme.soft)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.06)))
                            }
                        }
                        if hasFile {
                            pillButton(L.t("load_embedded", language), icon: "music.note.list") { loadEmbeddedLyrics() }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, tokens.spacing.cardPadding)
                    .padding(.vertical, 10)
                }
            }

            Text(L.t("timestamp_formats", language))
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .padding(.horizontal, 4)
                .padding(.top, 2)

            if !fixMessage.isEmpty {
                Text(fixMessage)
                    .font(tokens.typography.subtitle.weight(.semibold))
                    .foregroundColor(theme.soft)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Title and artist

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t("section_details", language)).menuSectionHeaderStyle()

            MenuGroupedSection {
                field(L.t("title_placeholder", language), text: $titleText)
                tokens.colors.divider.frame(height: 0.5)
                field(L.t("artist_placeholder", language), text: $artistText)
            }
        }
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text,
                  prompt: Text(placeholder).foregroundColor(tokens.colors.textSecondary.opacity(0.7)))
            .font(.system(size: 15))
            .foregroundColor(tokens.colors.textPrimary)
            .tint(theme.accent)
            .padding(.horizontal, tokens.spacing.cardPadding)
            .padding(.vertical, 13)
    }

    // MARK: Load

    private var loadButton: some View {
        Button { loadSong() } label: {
            Text(L.t("load_song", language))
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
    }

    // MARK: Pieces

    private func iconTile(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(theme.soft)
            .frame(width: 40, height: 40)
            .background(theme.tile, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func pillButton(_ title: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
                Text(title)
            }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(theme.soft)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Logic

    /// Pulls lyrics already stored with the song (.lrc sidecar / ID3 USLT / m4a) into the editor.
    private func loadEmbeddedLyrics() {
        guard let url = audioFileURL else { return }
        Task {
            let found = await LyricsReader.read(from: url)
            withAnimation(.easeInOut(duration: 0.2)) {
                if let found {
                    lyricsText = found
                    fixMessage = L.t("embedded_loaded", language)
                } else {
                    fixMessage = L.t("no_embedded", language)
                }
            }
            UINotificationFeedbackGenerator().notificationOccurred(found == nil ? .warning : .success)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            withAnimation(.easeInOut(duration: 0.2)) { fixMessage = "" }
        }
    }

    /// Rewrites every timestamp in the editor into canonical [mm:ss.xx].
    private func fixTimestamps() {
        let result = LyricsParser.normalize(lyricsText)
        lyricsText = result.text
        withAnimation(.easeInOut(duration: 0.2)) {
            fixMessage = result.changed > 0
                ? String(format: L.t("fixed_n", language), result.changed)
                : L.t("nothing_to_fix", language)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation(.easeInOut(duration: 0.2)) { fixMessage = "" }
        }
    }

    /// Rewrites every timestamp into `style` ([mm:ss] / [mm:ss.xx] / [mm:ss.xxx]).
    /// e.g. [01:23] -> [01:23.00] and [01:23.45] -> [01:23] (rounded).
    private func convertTimestamps(to style: TimestampStyle) {
        let result = LyricsParser.normalize(lyricsText, style: style)
        lyricsText = result.text
        withAnimation(.easeInOut(duration: 0.2)) {
            fixMessage = String(format: L.t("converted_n", language), result.changed, style.example)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation(.easeInOut(duration: 0.2)) { fixMessage = "" }
        }
    }

    private func updateSummary() {
        let parsed = LyricsParser.parse(lyricsText)
        lineCount = parsed.count
        stampedCount = parsed.filter(\.hasOriginalTime).count
    }

    private func handleFilePicker(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // Security-scoped access: needed to read a file picked from Files / iCloud.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // Copy to temp for persistent access
            let tempDir = FileManager.default.temporaryDirectory
            let dest = tempDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: url, to: dest)
                audioFileURL = dest
                mp3FileName = url.lastPathComponent
                hasFile = true
                hint = ""
                if titleText.isEmpty {
                    titleText = url.deletingPathExtension().lastPathComponent
                }
            } catch {
                hint = L.t("error_copy_failed", language) + error.localizedDescription
            }
        case .failure(let error):
            hint = error.localizedDescription
        }
    }

    private func loadSong() {
        hint = ""
        guard let fileURL = audioFileURL else {
            hint = L.t("error_choose_mp3", language)
            return
        }
        var parsed = LyricsParser.parse(lyricsText)
        guard !parsed.isEmpty else {
            hint = L.t("error_enter_lyrics", language)
            return
        }
        LyricsParser.distributeTimes(&parsed, duration: 0)
        lyrics = parsed
        songTitle = titleText.trimmingCharacters(in: .whitespaces).isEmpty
            ? fileURL.deletingPathExtension().lastPathComponent
            : titleText.trimmingCharacters(in: .whitespaces)
        artistName = artistText.trimmingCharacters(in: .whitespaces)
        audioManager.loadAudio(from: fileURL)
        withAnimation(.easeInOut(duration: 0.3)) {
            showPlayer = true
        }
    }
}

// MARK: - Press Button Style

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Upload Field Style (kept for any other screen that still uses it)

struct UploadFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.system(size: 14))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
            )
    }
}
