//
//  StreamPlayerView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  StreamPlayerView.swift
//  Full-screen player: tap to show/hide controls, double-tap sides to skip 10s,
//  server picker, status and retry. Driven entirely by PlaybackEngine.
//  Styled with the Accent Theme (AccentTheme.swift) and AppHeaderTheme.
//

import SwiftUI

struct StreamPlayerView: View {
    @Environment(StreamingHub.self) private var hub
    /// Re-renders the player live when the Accent Theme changes.
    @ObservedObject private var themeManager = AccentThemeManager.shared
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var flashForward: Bool?
    @State private var flashTask: Task<Void, Never>?
    @State private var dragBase: TimeInterval?
    @State private var dragTarget: TimeInterval?
    @State private var hudSuppressed = false   // hides the HUD while a skip / scrub gesture is in progress
    @State private var showOptions = false   // Episodes / Sources / Audio / Subtitles overlay
    @State private var optionsTab: PlayerOptionsPanel.Tab = .sources

    /// Seconds jumped by a double-tap on the left / right half.
    private static let skipStep: TimeInterval = 10

    private var engine: PlaybackEngine { hub.engine }
    private var theme: AccentTheme { themeManager.current }

    private var isBusy: Bool {
        switch engine.state {
        case .resolving, .starting: return true
        default: return false
        }
    }

    private var failureMessage: String? {
        if case .failed(let message) = engine.state { return message }
        return nil
    }

    private var showControls: Bool { !hudSuppressed && (controlsVisible || showOptions || engine.state != .playing) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: engine.player).ignoresSafeArea()
            gestureLayer
            subtitleOverlay
            if showControls { controls.transition(.opacity) }
            seekFeedback
            statusOverlay
            if showOptions { PlayerOptionsPanel(initialTab: optionsTab) { showOptions = false; interact() } }
        }
        .animation(.easeInOut(duration: 0.2), value: showControls)
        .animation(.easeInOut(duration: 0.22), value: showOptions)
        .animation(.easeInOut(duration: 0.15), value: flashForward)
        .tint(theme.accent)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleHide()
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    // MARK: Gestures

    private var gestureLayer: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    ExclusiveGesture(SpatialTapGesture(count: 2), SpatialTapGesture(count: 1))
                        .onEnded { value in
                            switch value {
                            case .first(let tap): skip(forward: tap.location.x >= geo.size.width / 2)
                            case .second: controlsVisible.toggle(); scheduleHide()
                            }
                        }
                )
                // Horizontal swipe scrubs: a full-width swipe moves up to two minutes.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { v in
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            if dragBase == nil { dragBase = engine.position }
                            hudSuppressed = true
                            controlsVisible = false
                            let span = max(engine.duration, 1)
                            let delta = Double(v.translation.width / max(geo.size.width, 1)) * min(span, 120)
                            dragTarget = min(max((dragBase ?? 0) + delta, 0), span)
                        }
                        .onEnded { v in
                            if let t = dragTarget {
                                engine.seek(to: t)
                            } else if v.translation.height > 140,
                                      v.translation.height > abs(v.translation.width) * 1.5,
                                      !showOptions {
                                // Clearly vertical swipe down: close the player.
                                hub.closePlayer()
                            }
                            hudSuppressed = false
                            dragBase = nil
                            dragTarget = nil
                        }
                )
        }
    }

    private func skip(forward: Bool) {
        engine.skip(by: forward ? Self.skipStep : -Self.skipStep)
        flashForward = forward
        hudSuppressed = true
        controlsVisible = false
        hideTask?.cancel()
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { flashForward = nil; hudSuppressed = false }
        }
    }

    @ViewBuilder private var seekFeedback: some View {
        if let target = dragTarget {
            Text(PlayerControlsBar.format(target))
                .font(.system(size: 28, weight: .bold, design: .monospaced))
                .foregroundStyle(LinearGradient(colors: theme.gradient, startPoint: .leading, endPoint: .trailing))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(theme.accent.opacity(0.55), lineWidth: 1))
                .allowsHitTesting(false)
        } else if let forward = flashForward {
            HStack {
                if forward { Spacer() }
                VStack(spacing: 4) {
                    Image(systemName: forward ? "forward.fill" : "backward.fill").font(.system(size: 26))
                    Text("\(Int(Self.skipStep))s").font(.system(size: 15, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .frame(width: 84, height: 84)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(theme.accent.opacity(0.55), lineWidth: 1))
                if !forward { Spacer() }
            }
            .padding(.horizontal, 48)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: Subtitles

    private var subtitleOverlay: some View {
        StreamSubtitleOverlay(text: engine.subtitleText, bottomInset: showControls ? 96 : 28)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard controlsVisible else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled, !showOptions { controlsVisible = false }
        }
    }

    private func interact() {
        controlsVisible = true
        scheduleHide()
    }

    // MARK: Controls

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar
                Spacer()
                if !isBusy && failureMessage == nil { transport }
                Spacer()
                PlayerControlsBar(
                    position: engine.position,
                    duration: engine.duration,
                    nextTitle: engine.nextEpisode.map { "E\($0.number)" },
                    onSeek: { engine.seek(to: $0) },
                    onNext: { engine.playNext() },
                    onInteract: interact
                )
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            roundButton("xmark") { hub.closePlayer() }
            VStack(alignment: .leading, spacing: 3) {
                AppHeaderTheme.eyebrowText("NOW PLAYING")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                Text(hub.playingTitle)
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if let ep = engine.episode, ep.id != ep.mediaID {
                    Text("S\(ep.season) · E\(ep.number) · \(ep.title)")
                        .font(.system(size: 12))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if engine.episodes.count > 1 {
                roundButton("list.bullet") { optionsTab = .episodes; showOptions = true }
            }
            roundButton("slider.horizontal.3") { optionsTab = .sources; showOptions = true }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var transport: some View {
        HStack(spacing: 44) {
            roundButton("gobackward.10", size: 52) { engine.skip(by: -10); interact() }
            Button { engine.togglePlayPause(); interact() } label: {
                Image(systemName: engine.state == .playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 76, height: 76)
                    .background(
                        Circle().fill(LinearGradient(colors: [theme.fab, theme.accent],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: theme.accent.opacity(0.45), radius: 14, y: 4)
            }
            .buttonStyle(.plain)
            roundButton("goforward.10", size: 52) { engine.skip(by: 10); interact() }
        }
    }

    private func roundButton(_ symbol: String, size: CGFloat = 42, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundColor(theme.soft)
                .frame(width: size, height: size)
                .contentShape(Circle())   // keep the full circle tappable now that it has no fill
        }
        .buttonStyle(.plain)
    }

    // MARK: Status

    @ViewBuilder private var statusOverlay: some View {
        if isBusy {
            VStack(spacing: 12) {
                ProgressView().tint(theme.accent).scaleEffect(1.3)
                Text(statusText)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(BS.secondary)
            }
            .allowsHitTesting(false)
        } else if let message = failureMessage {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 30)).foregroundColor(.orange)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                HStack(spacing: 12) {
                    pill("Retry", primary: true) { if let ep = engine.episode { engine.play(ep) } }
                    pill("Close", primary: false) { hub.closePlayer() }
                }
            }
        }
    }

    private var statusText: String {
        if case .starting(let server) = engine.state { return "Starting \(server)…" }
        return "Finding streams…"
    }

    private func pill(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background {
                    if primary {
                        Capsule().fill(theme.accent)
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}
