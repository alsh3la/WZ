//
//  PlayerView.swift
//  Wz
//
//  Created by rs on 25/07/2026.
//


//
//  PlayerView.swift
//  LyricsCorrector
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

    @State private var mode: PlayerMode = .listening
    @State private var activeIndex: Int = -1
    @State private var captureIndex: Int = 0
    @State private var capturedTimes: [TimeInterval?] = []
    @State private var showShareSheet = false
    @State private var shareURL: URL?
    @State private var showResetAlert = false

    var body: some View {
        ZStack {
            Theme.bgGradient
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                playerHeader
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 12)

                // Mode Toggle
                modeToggle
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)

                // Content
                if mode == .listening {
                    lyricsScrollView
                } else {
                    capturePanel
                }

                // Spacer
                Spacer(minLength: 8)

                // Player Controls
                playerControls
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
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

    // MARK: - Header

    var playerHeader: some View {
        VStack(spacing: 6) {
            HStack {
                Spacer()
                languageToggleButton
            }

            Text(artistName.isEmpty ? L.t("kicker", language) : artistName)
                .font(.system(size: 11, weight: .medium))
                .tracking(0.25)
                .foregroundColor(Theme.textDim)

            Text(songTitle)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.titleGradient)
                .lineLimit(1)

            Text(L.t("player_subtitle", language))
                .font(.system(size: 13))
                .foregroundColor(Theme.textDim)
        }
    }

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

    // MARK: - Mode Toggle

    var modeToggle: some View {
        HStack(spacing: 8) {
            modeButton(title: L.t("mode_listen", language), isActive: mode == .listening) {
                withAnimation { mode = .listening }
            }
            modeButton(title: L.t("mode_capture", language), isActive: mode == .capturing) {
                withAnimation { mode = .capturing }
            }
            modeButton(title: L.t("mode_new_song", language), isActive: false, isGhost: true) {
                audioManager.stop()
                withAnimation(.easeInOut(duration: 0.3)) {
                    showPlayer = false
                }
            }
        }
    }

    func modeButton(title: String, isActive: Bool, isGhost: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isActive ? Theme.textBright : Theme.textMid)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(isActive ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.04)))
                        .overlay(
                            Capsule()
                                .stroke(
                                    isActive ? Color.clear : (isGhost ? Color.white.opacity(0.12) : Theme.border),
                                    lineWidth: 1
                                )
                        )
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
                        // Top spacer
                        Color.clear.frame(height: geo.size.height * 0.4)
                            .id("top")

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

                        // Bottom spacer
                        Color.clear.frame(height: geo.size.height * 0.4)
                            .id("bottom")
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

        return HStack(spacing: 4) {
            Text(line.text)
                .font(line.isInstrumental
                      ? .system(size: 14, weight: .light, design: .default)
                      : .system(size: 21, weight: .bold, design: .default))
                .italic(line.isInstrumental)
                .multilineTextAlignment(.center)
                .foregroundColor(
                    isActive ? Theme.textBright
                    : isNear ? Theme.textMid
                    : Theme.textDim
                )
                .opacity(isActive ? 1 : isNear ? 0.75 : 0.45)
                .scaleEffect(isActive ? 1.08 : 1)
                .shadow(
                    color: isActive ? Theme.accent.opacity(0.45) : .clear,
                    radius: 12
                )
                .animation(.easeOut(duration: 0.4), value: isActive)
                .animation(.easeOut(duration: 0.4), value: isNear)

            if !line.hasOriginalTime {
                Text("•")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(Theme.gold)
                    .opacity(isActive ? 1 : 0.45)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: - Capture Panel

    var capturePanel: some View {
        VStack(spacing: 0) {
            // Target Card
            captureTargetCard
                .padding(.horizontal, 24)
                .padding(.bottom, 12)

            // Capture List
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(lyrics.enumerated()), id: \.element.id) { index, line in
                            captureRowView(line: line, index: index)
                                .id(index)
                                .onTapGesture {
                                    captureIndex = index
                                    withAnimation { proxy.scrollTo(index, anchor: .center) }
                                }
                        }
                    }
                    .padding(.bottom, 80)
                }
                .onChange(of: captureIndex) { _, idx in
                    withAnimation { proxy.scrollTo(idx, anchor: .center) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Fixed Mark Button
            markButton
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
        }
    }

    var captureTargetCard: some View {
        let isDone = captureIndex >= lyrics.count
        let currentLine = captureIndex < lyrics.count ? lyrics[captureIndex] : nil

        return VStack(spacing: 8) {
            Text(L.t("next_line", language))
                .font(.system(size: 10, weight: .bold))
                .tracking(0.2)
                .foregroundColor(Theme.gold)

            Text(currentLine?.text ?? (isDone ? L.t("all_done", language) : "—"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(isDone ? Theme.textDim : Theme.textBright)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if let line = currentLine {
                let label = line.hasOriginalTime ? L.t("current_time_label", language) : L.t("estimated_time_label", language)
                Text(label + LyricsParser.fmtTime(line.time ?? 0))
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textDim)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Theme.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(isDone ? Theme.border : Theme.gold.opacity(0.25), lineWidth: 1)
                )
        )
    }

    var markButton: some View {
        let isDone = captureIndex >= lyrics.count
        return Button {
            doMark()
        } label: {
            Text(L.t("mark_now", language))
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(isDone ? Theme.textDim : Color(red: 0.094, green: 0.067, blue: 0.035))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isDone ? AnyShapeStyle(Color(red: 0.157, green: 0.141, blue: 0.196)) : AnyShapeStyle(Theme.goldGradient))
                        .shadow(
                            color: isDone ? .clear : Color.black.opacity(0.5),
                            radius: 14, y: 8
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(isDone ? Color.clear : Theme.gold.opacity(0.25), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(PressStyle())
        .disabled(isDone)
    }

    func captureRowView(line: LyricLine, index: Int) -> some View {
        let isCaptured = capturedTimes[index] != nil
        let isCurrent = index == captureIndex
        let noOriginal = !line.hasOriginalTime && !isCaptured

        return HStack(spacing: 10) {
            Text(line.text)
                .font(.system(size: 13))
                .foregroundColor(isCaptured ? Theme.textBright : Theme.textMid)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(timeDisplay(for: line, index: index))
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundColor(
                    noOriginal ? Theme.danger
                    : isCaptured ? Theme.gold
                    : Theme.textDim
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isCurrent ? Theme.accent.opacity(0.12) : Color.clear)
        )
    }

    func timeDisplay(for line: LyricLine, index: Int) -> String {
        if let captured = capturedTimes[index] {
            return LyricsParser.fmtTime(captured)
        } else if let original = line.time {
            return LyricsParser.fmtTime(original) + (line.hasOriginalTime ? L.t("tag_original", language) : L.t("tag_estimated", language))
        }
        return "—"
    }

    // MARK: - Player Controls

    var playerControls: some View {
        VStack(spacing: 0) {
            // Scrubber
            ScrubberView(
                progress: audioManager.progress,
                onSeek: { audioManager.seekToProgress($0) }
            )
            .padding(.bottom, 10)

            // Times
            HStack {
                Text(LyricsParser.fmtTime(audioManager.currentTime))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.textDim)
                Spacer()
                Text(LyricsParser.fmtTime(audioManager.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.textDim)
            }
            .padding(.bottom, 14)
            .environment(\.layoutDirection, .leftToRight)

            // Control Buttons
            HStack(spacing: 28) {
                // Back 10
                Button {
                    audioManager.skip(seconds: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Theme.textBright)
                }
                .buttonStyle(ControlButtonStyle())

                // Play/Pause
                Button {
                    audioManager.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Theme.accentGradient)
                            .frame(width: 58, height: 58)
                            .shadow(color: Theme.accent.opacity(0.35), radius: 12, y: 4)

                        Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                            .offset(x: audioManager.isPlaying ? 0 : 2)
                    }
                }
                .buttonStyle(.plain)

                // Forward 10
                Button {
                    audioManager.skip(seconds: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Theme.textBright)
                }
                .buttonStyle(ControlButtonStyle())
            }

            // Status
            Text(audioManager.statusText(language))
                .font(.system(size: 11))
                .foregroundColor(Theme.textDim)
                .tracking(0.04)
                .padding(.top, 12)

            // Capture Actions (only in capture mode)
            if mode == .capturing {
                captureActionButtons
                    .padding(.top, 12)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Theme.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Theme.border, lineWidth: 1)
                )
        )
    }

    var captureActionButtons: some View {
        HStack(spacing: 8) {
            Button { doUndo() } label: {
                Text(L.t("undo_last", language))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textMid)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)

            Button { showResetAlert = true } label: {
                Text(L.t("reset_all", language))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textMid)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)

            Button { doExport() } label: {
                Text(L.t("export_lrc", language))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textBright)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Theme.accent.opacity(0.15))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Theme.accent.opacity(0.3), lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)
        }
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
        guard captureIndex < lyrics.count else { return }
        capturedTimes[captureIndex] = audioManager.currentTime
        captureIndex += 1
    }

    private func doUndo() {
        guard captureIndex > 0 else { return }
        captureIndex -= 1
        capturedTimes[captureIndex] = nil
    }

    private func resetCapture() {
        capturedTimes = lyrics.map { _ in nil }
        captureIndex = 0
    }

    private func doExport() {
        var exportLines = lyrics
        for i in 0..<exportLines.count {
            if let captured = capturedTimes[i] {
                exportLines[i].time = captured
            }
        }
        let lrcString = LyricsParser.exportLRC(exportLines, title: songTitle)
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
}

// MARK: - Scrubber View

struct ScrubberView: View {
    let progress: Double
    let onSeek: (Double) -> Void
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var currentProgress: Double {
        isDragging ? dragProgress : progress
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                // Track
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 4)
                    .clipShape(Capsule())

                // Fill
                Rectangle()
                    .fill(Theme.accentGradient)
                    .frame(width: max(0, width * currentProgress), height: 4)
                    .clipShape(Capsule())

                // Handle
                Circle()
                    .fill(Theme.textBright)
                    .frame(width: 12, height: 12)
                    .shadow(color: Theme.accent.opacity(0.7), radius: 6)
                    .offset(x: max(0, width * currentProgress) - 6)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let pct = max(0, min(1, value.location.x / width))
                        dragProgress = pct
                    }
                    .onEnded { _ in
                        onSeek(dragProgress)
                        isDragging = false
                    }
            )
        }
        .frame(height: 20)
    }
}

// MARK: - Control Button Style

struct ControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : (configuration.isPressed ? 1.08 : 1))
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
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
