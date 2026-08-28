//
//  UploadView.swift
//  Wz
//
//  Created by rs on 25/07/2026.
//


//
//  UploadView.swift
//  LyricsCorrector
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

    @State private var mp3FileName = ""
    @State private var hasFile = false
    @State private var lyricsText = ""
    @State private var titleText = ""
    @State private var artistText = ""
    @State private var hint = ""
    @State private var showFilePicker = false
    @State private var audioFileURL: URL?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Header
                VStack(spacing: 6) {
                    HStack {
                        Spacer()
                        languageToggleButton
                    }

                    Text(L.t("kicker", language))
                        .font(.system(size: 11, weight: .medium))
                        .tracking(0.25)
                        .foregroundColor(Theme.textDim)

                    Text(L.t("upload_title", language))
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(Theme.titleGradient)

                    Text(L.t("upload_subtitle", language))
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textDim)
                        .padding(.top, 4)
                }
                .padding(.top, 20)
                .padding(.bottom, 24)

                // MP3 File
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("step1_title", language))
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textMid)

                    Button {
                        showFilePicker = true
                    } label: {
                        HStack {
                            Image(systemName: "doc.fill")
                            Text(L.t("choose_file", language))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.textBright)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Theme.accentGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)

                    Text(hasFile ? mp3FileName : L.t("no_file_chosen", language))
                        .font(.system(size: 11))
                        .foregroundColor(hasFile ? Theme.gold : Theme.textDim)
                }
                .padding(.horizontal, 4)

                // Lyrics Input
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("step2_title", language))
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textMid)
                        .fixedSize(horizontal: false, vertical: true)

                    ZStack(alignment: .topLeading) {
                        if lyricsText.isEmpty {
                            Text(L.t("lyrics_placeholder", language))
                                .font(.system(size: 13))
                                .foregroundColor(Theme.textDim)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $lyricsText)
                            .font(.system(size: 13))
                            .foregroundColor(Theme.textBright)
                            .scrollContentBackground(.hidden)
                            .background(Theme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Theme.border, lineWidth: 1)
                            )
                            .frame(minHeight: 180)
                    }
                }
                .padding(.horizontal, 4)

                // Title & Artist
                HStack(spacing: 10) {
                    TextField(L.t("title_placeholder", language), text: $titleText)
                        .textFieldStyle(UploadFieldStyle())
                    TextField(L.t("artist_placeholder", language), text: $artistText)
                        .textFieldStyle(UploadFieldStyle())
                }

                // Load Button
                Button {
                    loadSong()
                } label: {
                    Text(L.t("load_song", language))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Theme.textBright)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Theme.accentGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(PressStyle())

                // Hint
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.danger)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .background(Theme.bgGradient)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [UTType.audio],
            allowsMultipleSelection: false
        ) { result in
            handleFilePicker(result)
        }
    }

    private func handleFilePicker(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // Copy to temp for persistent access
            let tempDir = FileManager.default.temporaryDirectory
            let dest = tempDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: url, to: dest)
                audioFileURL = dest
                mp3FileName = url.lastPathComponent
                hasFile = true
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

// MARK: - Language Toggle

extension UploadView {
    var languageToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                language = language == .ar ? .en : .ar
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                Text(language.toggleLabel)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Theme.textMid)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.05))
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Upload Field Style

struct UploadFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.system(size: 13))
            .foregroundColor(Theme.textBright)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Theme.border, lineWidth: 1)
            )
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
