//
//  PlayerView.swift
//  Grim
//
//  Step 2 of the Lyrics Corrector: listen, capture timings, export LRC.
//  Built on the app's design system (Menu tokens, AppHeaderTheme, Accent Theme).
//  The screen header (title, language, Pro Editor) lives in LyricsCorrectorHostView.
//

import SwiftUI
import UIKit

struct PlayerView: View {
    @ObservedObject var audioManager: AudioManager
    @Binding var lyrics: [LyricLine]
    let songTitle: String
    let artistName: String
    @Binding var showPlayer: Bool
    @Binding var language: AppLanguage

    @Environment(\.menuTokens) private var tokens
    /// Re-renders live when the Accent Theme changes.
    @ObservedObject private var themeManager = AccentThemeManager.shared

    @State private var mode: PlayerMode = .listening
    @State private var activeIndex: Int = -1
    @State private var captureIndex: Int = 0
    @State private var capturedTimes: [TimeInterval?] = []
    @State private var showShareSheet = false
    @State private var shareURL: URL?
    @State private var showResetAlert = false
    @State private var embedMessage = ""

    private var theme: AccentTheme { themeManager.current }
    private var accentGradient: LinearGradient {
        LinearGradient(colors: [theme.fab, theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(L.t("player_subtitle", language))
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, tokens.spacing.horizontalPadding + 4)
                .padding(.bottom, 10)

            modeToggle
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.bottom, 12)

            if mode == .listening {
                lyricsScrollView
            } else {
                capturePanel
            }

            Spacer(minLength: 8)

            playerControls
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.bottom, 16)
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = shareURL {
                ShareSheet(items: [url])
            }
        }
        .alert(L.t("reset_alert_title", language), isPresented: $showResetAlert) {
            Button(L.t("cancel", language), role: .cancel) {}
            Button(L.t("reset_all", language), role: .destructive) { resetCapture() }
        } message: {
            Text(L.t("reset_alert_message", language))
        }
        .onChange(of: audioManager.currentTime) { _, newValue in
            updateActiveLine(time: newValue)
        }
        .onAppear {
            capturedTimes = lyrics.map { _ in nil }
        }
    }

    // MARK: - Shared card chrome

    private func card(radius: CGFloat = 18, stroke: Color? = nil) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(tokens.colors.groupBackground)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(stroke ?? tokens.colors.divider, lineWidth: 1)
            )
    }

    // MARK: - Mode Toggle

    var modeToggle: some View {
        HStack(spacing: 8) {
            modeButton(title: L.t("mode_listen", language), isActive: mode == .listening) {
                withAnimation { mode = .listening }
            }
            modeButton(title: L.t("mode_capture", language), isActive: mode == .capturing) {
                withAnimation { mode = .capturing }
            }
            Spacer(minLength: 0)
            modeButton(title: L.t("mode_new_song", language), isActive: false) {
                audioManager.stop()
                withAnimation(.easeInOut(duration: 0.3)) {
                    showPlayer = false
                }
            }
        }
    }

    func modeButton(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(isActive ? .white : tokens.colors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(isActive ? AnyShapeStyle(accentGradient) : AnyShapeStyle(Color.white.opacity(0.06)))
                )
                .overlay(
                    Capsule().stroke(isActive ? Color.clear : tokens.colors.divider, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Lyrics Scroll View

    var lyricsScrollView: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: geo.size.height * 0.4)

                        ForEach(Array(lyrics.enumerated()), id: \.element.id) { index, line in
                            lyricLineView(line: line, index: index)
                                .id(index)
                                .onTapGesture {
                                    if let t = line.time {
                                        audioManager.seek(to: t)
                                        if !audioManager.isPlaying {
                                            audioManager.togglePlayPause()
                                        }
                                    }
                                }
                        }

                        Color.clear.frame(height: geo.size.height * 0.4)
                    }
                }
                .mask(
                    LinearGradient(
                        colors: [.clear, .black, .black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: activeIndex) { _, idx in
                    withAnimation(.easeOut(duration: 0.4)) {
                        proxy.scrollTo(idx, anchor: .center)
                    }
                }
            }
        }
    }

    func lyricLineView(line: LyricLine, index: Int) -> some View {
        let isActive = index == activeIndex
        let isNear = abs(index - activeIndex) == 1

        return HStack(spacing: 6) {
            Text(line.text)
                .font(line.isInstrumental
                      ? .system(size: 14, weight: .light, design: .rounded)
                      : .system(size: 22, weight: .bold, design: .rounded))
                .italic(line.isInstrumental)
                .multilineTextAlignment(.center)
                .foregroundColor(
                    isActive ? tokens.colors.textPrimary
                    : isNear ? tokens.colors.textSecondary
                    : tokens.colors.textEyebrow
                )
                .opacity(isActive ? 1 : isNear ? 0.8 : 0.55)
                .scaleEffect(isActive ? 1.06 : 1)
                .shadow(color: isActive ? theme.accent.opacity(0.5) : .clear, radius: 12)
                .animation(.easeOut(duration: 0.4), value: isActive)
                .animation(.easeOut(duration: 0.4), value: isNear)

            // Dot = this line has no timestamp yet (its time is estimated).
            if !line.hasOriginalTime {
                Circle()
                    .fill(theme.soft)
                    .frame(width: 6, height: 6)
                    .opacity(isActive ? 1 : 0.5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: - Capture Panel

    var capturePanel: some View {
        VStack(spacing: 0) {
            captureTargetCard
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.bottom, 12)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(lyrics.enumerated()), id: \.element.id) { index, line in
                            captureRowView(line: line, index: index)
                                .id(index)
                                .onTapGesture {
                                    captureIndex = index
                                    withAnimation { proxy.scrollTo(index, anchor: .center) }
                                }
                        }
                    }
                    .padding(.horizontal, tokens.spacing.horizontalPadding - 4)
                    .padding(.bottom, 80)
                }
                .onChange(of: captureIndex) { _, idx in
                    withAnimation { proxy.scrollTo(idx, anchor: .center) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            markButton
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.bottom, 8)
        }
    }

    var captureTargetCard: some View {
        let isDone = captureIndex >= lyrics.count
        let currentLine = captureIndex < lyrics.count ? lyrics[captureIndex] : nil

        return VStack(spacing: 8) {
            AppHeaderTheme.eyebrowText(L.t("next_line", language).uppercased())

            Text(currentLine?.text ?? (isDone ? L.t("all_done", language) : "—"))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(isDone ? tokens.colors.textSecondary : tokens.colors.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if let line = currentLine {
                let label = line.hasOriginalTime ? L.t("current_time_label", language) : L.t("estimated_time_label", language)
                Text(label + LyricsParser.fmtTime(line.time ?? 0))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(tokens.colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
        .background(card(stroke: isDone ? nil : theme.accent.opacity(0.35)))
    }

    var markButton: some View {
        let isDone = captureIndex >= lyrics.count
        return Button {
            doMark()
        } label: {
            Text(L.t("mark_now", language))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(isDone ? tokens.colors.textSecondary : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(isDone ? AnyShapeStyle(Color.white.opacity(0.06)) : AnyShapeStyle(accentGradient))
                )
                .shadow(color: isDone ? .clear : theme.accent.opacity(0.35), radius: 14, y: 6)
        }
        .buttonStyle(PressStyle())
        .disabled(isDone)
    }

    func captureRowView(line: LyricLine, index: Int) -> some View {
        let captured = capturedTime(at: index)
        let isCaptured = captured != nil
        let isCurrent = index == captureIndex
        let noOriginal = !line.hasOriginalTime && !isCaptured

        return HStack(spacing: 10) {
            Text(line.text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundColor(isCaptured ? tokens.colors.textPrimary : tokens.colors.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(timeDisplay(for: line, index: index))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(
                    noOriginal ? tokens.colors.destructive
                    : isCaptured ? theme.soft
                    : tokens.colors.textEyebrow
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? theme.accent.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private func capturedTime(at index: Int) -> TimeInterval? {
        index < capturedTimes.count ? capturedTimes[index] : nil
    }

    func timeDisplay(for line: LyricLine, index: Int) -> String {
        if let captured = capturedTime(at: index) {
            return LyricsParser.fmtTime(captured)
        } else if let original = line.time {
            return LyricsParser.fmtTime(original) + (line.hasOriginalTime ? L.t("tag_original", language) : L.t("tag_estimated", language))
        }
        return "—"
    }

    // MARK: - Player Controls

    var playerControls: some View {
        VStack(spacing: 0) {
            ScrubberView(
                progress: audioManager.progress,
                onSeek: { audioManager.seekToProgress($0) }
            )
            .padding(.bottom, 10)

            HStack {
                Text(LyricsParser.fmtTime(audioManager.currentTime))
                Spacer()
                Text(LyricsParser.fmtTime(audioManager.duration))
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.bottom, 14)
            .environment(\.layoutDirection, .leftToRight)

            HStack(spacing: 30) {
                Button {
                    audioManager.skip(seconds: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .buttonStyle(ControlButtonStyle())

                Button {
                    audioManager.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(accentGradient)
                            .frame(width: 60, height: 60)
                            .shadow(color: theme.accent.opacity(0.4), radius: 12, y: 4)

                        Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                            .offset(x: audioManager.isPlaying ? 0 : 2)
                    }
                }
                .buttonStyle(ControlButtonStyle())

                Button {
                    audioManager.skip(seconds: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .buttonStyle(ControlButtonStyle())
            }
            .environment(\.layoutDirection, .leftToRight)

            Text(audioManager.statusText(language))
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .padding(.top, 12)

            if mode == .capturing {
                captureActionButtons
                    .padding(.top, 12)
            }
        }
        .padding(18)
        .background(card(radius: 22))
    }

    var captureActionButtons: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ghostActionButton(L.t("undo_last", language)) { doUndo() }
                ghostActionButton(L.t("reset_all", language)) { showResetAlert = true }

                Button { doExport() } label: {
                    Text(L.t("export_lrc", language))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accentGradient)
                        )
                }
                .buttonStyle(PressStyle())
            }

            Button { doEmbed() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                    Text(L.t("embed_in_song", language))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundColor(theme.soft)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(tokens.colors.divider, lineWidth: 1)
                        )
                )
            }
            .buttonStyle(PressStyle())

            if !embedMessage.isEmpty {
                Text(embedMessage)
                    .font(tokens.typography.subtitle.weight(.semibold))
                    .foregroundColor(theme.soft)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
        }
    }

    private func ghostActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.colors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(tokens.colors.divider, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Capture Logic

    private func updateActiveLine(time: TimeInterval) {
        var idx = 0
        for i in 0..<lyrics.count {
            if time >= (lyrics[i].time ?? 0) {
                idx = i
            } else {
                break
            }
        }
        if idx != activeIndex {
            activeIndex = idx
        }
    }

    private func doMark() {
        guard captureIndex < lyrics.count, captureIndex < capturedTimes.count else { return }
        capturedTimes[captureIndex] = audioManager.currentTime
        captureIndex += 1
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func doUndo() {
        guard captureIndex > 0 else { return }
        captureIndex -= 1
        if captureIndex < capturedTimes.count { capturedTimes[captureIndex] = nil }
    }

    private func resetCapture() {
        capturedTimes = lyrics.map { _ in nil }
        captureIndex = 0
    }

    private func currentLRC() -> String {
        var exportLines = lyrics
        for i in 0..<exportLines.count {
            if let captured = capturedTime(at: i) {
                exportLines[i].time = captured
            }
        }
        return LyricsParser.exportLRC(exportLines, title: songTitle)
    }

    private func doExport() {
        let lrcString = currentLRC()
        let safeName = songTitle.replacingOccurrences(of: "[^\\w\\u0600-\\u06FF-]+", with: "-", options: .regularExpression)

        // Save into Documents/LyricsExports (not the temp dir) so the file the
        // Inbox points to actually survives past this session.
        let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let exportsDir = documentsDir.appendingPathComponent("LyricsExports", isDirectory: true)
        try? FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)

        let url = exportsDir.appendingPathComponent(safeName + "-corrected.lrc")
        try? lrcString.write(to: url, atomically: true, encoding: .utf8)
        shareURL = url
        showShareSheet = true

        InboxStore.shared.addExportedLRC(fileURL: url, songTitle: songTitle)
    }

    /// Writes the corrected lyrics into the loaded song. Songs picked from Files are
    /// only a temp copy, so those get a tagged copy in Documents/LyricsExports instead.
    private func doEmbed() {
        guard var target = audioManager.loadedURL else { return }
        let fm = FileManager.default
        let docs = LibraryStore.documents.resolvingSymlinksInPath().path
        let inLibrary = target.resolvingSymlinksInPath().path.hasPrefix(docs + "/")
        var copied = false

        do {
            if !inLibrary {
                let dir = LibraryStore.documents.appendingPathComponent("LyricsExports", isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(target.lastPathComponent)
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: target, to: dest)
                target = dest
                copied = true
            }

            let outcome = try LyricsEmbedder.embed(currentLRC(), into: target)
            let songURL = target
            Task { await MusicLyricsStore.shared.invalidate(songURL) }

            switch outcome {
            case .embedded: embedMessage = L.t(copied ? "embedded_copy" : "embedded_ok", language)
            case .sidecar:  embedMessage = L.t("embedded_sidecar", language)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
        } catch {
            embedMessage = L.t("embed_failed", language) + error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            withAnimation(.easeInOut(duration: 0.2)) { embedMessage = "" }
        }
    }
}

// MARK: - Scrubber View

struct ScrubberView: View {
    let progress: Double
    let onSeek: (Double) -> Void
    @ObservedObject private var themeManager = AccentThemeManager.shared
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var currentProgress: Double {
        isDragging ? dragProgress : progress
    }

    var body: some View {
        let theme = themeManager.current
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 4)

                Capsule()
                    .fill(LinearGradient(colors: [theme.fab, theme.accent], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, width * currentProgress), height: 4)

                Circle()
                    .fill(Color.white)
                    .frame(width: 13, height: 13)
                    .shadow(color: theme.accent.opacity(0.7), radius: 6)
                    .offset(x: max(0, width * currentProgress) - 6.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        dragProgress = max(0, min(1, value.location.x / max(width, 1)))
                    }
                    .onEnded { _ in
                        onSeek(dragProgress)
                        isDragging = false
                    }
            )
        }
        .frame(height: 20)
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Control Button Style

struct ControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
