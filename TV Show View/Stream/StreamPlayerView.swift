//
//  StreamPlayerView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  StreamPlayerView.swift
//  Full-screen player: tap to show/hide controls, double-tap sides to skip 10s,
//  server picker, status and retry. Driven entirely by PlaybackEngine.
//  Skip Intro button (SkipDB / IntroDB / TheIntroDB), Up Next card over the
//  credits, and scrubber markers for recap / intro / credits / preview.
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
    @State private var aspectFlash: String?   // brief "Fill" / "16:9" label after the top-bar button
    @State private var aspectTask: Task<Void, Never>?
    @State private var optionsTab: PlayerOptionsPanel.Tab = .sources
    @State private var boosting = false                 // long-press 2x speed
    @State private var adjustKind: AdjustKind?          // vertical swipe: brightness (left) / volume (right)
    @State private var adjustBase: Float = 0
    @State private var originalBrightness: CGFloat?
    @State private var levelHUD: LevelHUD?
    @State private var levelTask: Task<Void, Never>?
    // Skip Intro overlay (length / window are edited in Player Options > Intro).
    @AppStorage(IntroSkip.enabledKey) private var introEnabled = true
    @AppStorage(IntroSkip.secondsKey) private var introSeconds = IntroSkip.defaultSeconds
    @AppStorage(IntroSkip.windowKey) private var introWindow = IntroSkip.defaultWindow
    @State private var introSkippedFor: String?   // episode id whose button was already used / swiped away
    @State private var introDrag: CGFloat = 0     // live horizontal drag of the button
    @State private var introPressed = false
    @State private var introArmed = false         // drag passed the dismiss threshold
    // Up Next card (shown over the outro; its data comes from TheIntroDB credits).
    @State private var upNextDismissedFor: String?   // episode id whose card was dismissed
    @State private var upNextDrag: CGFloat = 0
    @State private var upNextPressed = false

    private enum AdjustKind { case brightness, volume }
    private struct LevelHUD: Equatable { let kind: AdjustKind; let value: Float }

    /// Seconds jumped by a double-tap on the left / right half.
    private static let skipStep: TimeInterval = 10
    /// With no credits data, the Up Next card appears over the last seconds of the episode.
    private static let upNextFallbackTail: TimeInterval = 30

    private var engine: PlaybackEngine { hub.engine }
    private var theme: AccentTheme { themeManager.current }

    private var isBusy: Bool {
        switch engine.state {
        case .resolving, .starting, .reconnecting, .waitingForNetwork: return true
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
            PlayerSurface(player: engine.player, suspended: engine.videoSuspended).ignoresSafeArea()
            backdropLayer
            gestureLayer
            subtitleOverlay
            if showControls { controls.transition(.opacity) }
            introSkipOverlay
            upNextOverlay
            seekFeedback
            boostBadge
            levelOverlay
            aspectBadge
            SystemVolumeBridge().frame(width: 1, height: 1).allowsHitTesting(false)
            statusOverlay
            if showOptions { PlayerOptionsPanel(initialTab: optionsTab) { showOptions = false; interact() } }
        }
        .animation(.easeInOut(duration: 0.2), value: showControls)
        .animation(.easeInOut(duration: 0.5), value: showBackdrop)   // fades out when playback starts
        .animation(.easeInOut(duration: 0.22), value: showOptions)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: showIntroSkip)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: showUpNext)
        .animation(.easeInOut(duration: 0.15), value: flashForward)
        .animation(.easeInOut(duration: 0.15), value: boosting)
        .animation(.easeOut(duration: 0.12), value: levelHUD)
        .animation(.easeOut(duration: 0.15), value: aspectFlash)
        .tint(theme.accent)
        .onChange(of: engine.state) { _, new in
            // Initial boot is over once video plays (or the attempt failed): release the boot-time lock.
            switch new {
            case .playing, .failed: OrientationController.releaseAfterBoot()
            default: break
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            OrientationController.lockLandscape()   // no-op when the hub already locked
            scheduleHide()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            OrientationController.restore()
            endBoost()
            if let b = originalBrightness { UIScreen.main.brightness = b }   // give the screen back as it was
        }
    }

    // MARK: Backdrop

    /// Visible while streams are being found / started, on failure, and while paused; gone once video plays.
    private var showBackdrop: Bool {
        guard hub.playingBackdrop != nil else { return false }
        switch engine.state {
        case .resolving, .starting, .paused, .failed: return true
        default: return false
        }
    }

    @ViewBuilder private var backdropLayer: some View {
        if showBackdrop { PlayerBackdropView(url: hub.playingBackdrop).transition(.opacity) }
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
                            guard !boosting else { return }
                            // Vertical swipe on the left / right third: brightness / volume (middle third still closes).
                            if adjustKind == nil, dragBase == nil,
                               abs(v.translation.height) > abs(v.translation.width) {
                                let x = v.startLocation.x / max(geo.size.width, 1)
                                if x < 0.33 {
                                    if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
                                    adjustKind = .brightness
                                    adjustBase = Float(UIScreen.main.brightness)
                                } else if x > 0.67 {
                                    adjustKind = .volume
                                    adjustBase = SystemVolume.current
                                }
                                if adjustKind != nil { hudSuppressed = true; controlsVisible = false }
                            }
                            if let kind = adjustKind {
                                let delta = Float(-v.translation.height / max(geo.size.height * 0.7, 1))
                                let value = min(max(adjustBase + delta, 0), 1)
                                if kind == .brightness { UIScreen.main.brightness = CGFloat(value) } else { SystemVolume.set(value) }
                                levelTask?.cancel()
                                levelHUD = LevelHUD(kind: kind, value: value)
                                return
                            }
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            if dragBase == nil { dragBase = engine.position }
                            hudSuppressed = true
                            controlsVisible = false
                            let span = max(engine.duration, 1)
                            let delta = Double(v.translation.width / max(geo.size.width, 1)) * min(span, 120)
                            dragTarget = min(max((dragBase ?? 0) + delta, 0), span)
                        }
                        .onEnded { v in
                            if adjustKind != nil {
                                adjustKind = nil
                                hudSuppressed = false
                                levelTask?.cancel()
                                levelTask = Task {
                                    try? await Task.sleep(for: .milliseconds(600))
                                    if !Task.isCancelled { levelHUD = nil }
                                }
                                return
                            }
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
                .simultaneousGesture(boostGesture)
        }
    }

    // MARK: Aspect ratio

    private func cycleAspect() {
        engine.cycleAspect()
        aspectFlash = engine.aspect.title
        aspectTask?.cancel()
        aspectTask = Task {
            try? await Task.sleep(for: .milliseconds(1100))
            if !Task.isCancelled { aspectFlash = nil }
        }
        interact()
    }

    @ViewBuilder private var aspectBadge: some View {
        if let text = aspectFlash {
            VStack {
                Text(text)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .padding(.top, 70)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: Hold for 2x

    private var boostGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.45, maximumDistance: 20)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, _) = value, !boosting, engine.state == .playing, adjustKind == nil else { return }
                beginBoost()
            }
            .onEnded { _ in endBoost() }
    }

    private func beginBoost() {
        boosting = true
        engine.setRate(2)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        hudSuppressed = true
        controlsVisible = false
        hideTask?.cancel()
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        engine.setRate(1)
        hudSuppressed = false
    }

    @ViewBuilder private var boostBadge: some View {
        if boosting {
            VStack {
                // Same tiny, background-free look as the double-tap skip flash.
                VStack(spacing: 2) {
                    Image(systemName: "forward.fill").font(.system(size: 14, weight: .semibold))
                    Text("2×").font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.6), radius: 4)
                .padding(.top, 24)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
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
            let delta = target - (dragBase ?? engine.position)
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(PlayerControlsBar.format(target))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Text(Self.deltaText(delta))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(delta >= 0 ? Color(hex: 0x46D6B4) : Color(hex: 0xFF8A80))
            }
            .monospacedDigit()
            .shadow(color: .black.opacity(0.6), radius: 6)
            .allowsHitTesting(false)
        } else if let forward = flashForward {
            HStack {
                if forward { Spacer() }
                // Tiny, background-free flash: just the glyph and the seconds.
                VStack(spacing: 2) {
                    Image(systemName: forward ? "forward.fill" : "backward.fill").font(.system(size: 14, weight: .semibold))
                    Text("\(Int(Self.skipStep))s").font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.6), radius: 4)
                if !forward { Spacer() }
            }
            .padding(.horizontal, 48)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// "+9s", "-12s", "+1:05" for the scrub HUD.
    private static func deltaText(_ delta: TimeInterval) -> String {
        let t = Int(abs(delta).rounded())
        let sign = delta < 0 ? "-" : "+"
        return t >= 60 ? "\(sign)\(t / 60):" + String(format: "%02d", t % 60) : "\(sign)\(t)s"
    }

    // MARK: Brightness / volume HUD (minimal: icon + thin bar, no background)

    @ViewBuilder private var levelOverlay: some View {
        if let hud = levelHUD {
            HStack {
                if hud.kind == .volume { Spacer() }
                VStack(spacing: 8) {
                    Image(systemName: hud.kind == .brightness
                          ? "sun.max.fill"
                          : (hud.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                        .font(.system(size: 14, weight: .semibold))
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.white.opacity(0.25))
                        Capsule().fill(Color.white).frame(height: 96 * CGFloat(hud.value))
                    }
                    .frame(width: 4, height: 96)
                }
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.5), radius: 4)
                if hud.kind == .brightness { Spacer() }
            }
            .padding(.horizontal, 28)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: Skip Intro overlay

    /// What the Skip Intro button does right now. nil = hidden.
    private struct IntroPlan {
        let seekTo: TimeInterval?   // online timestamps: end of the intro. nil: jump forward by the manual skip length.
        let remaining: CGFloat      // 1 → 0 countdown line
        let detail: String
    }

    /// Series episodes only, once per episode. With online timestamps (SkipDB, else IntroDB / TheIntroDB)
    /// the button shows exactly during the intro; if none of them has one (lookup finished empty, off, or
    /// no IMDb id) the manual window + skip length apply.
    private var introPlan: IntroPlan? {
        guard introEnabled, !showOptions, !hudSuppressed, !boosting, failureMessage == nil, !isBusy,
              engine.state == .playing, let ep = engine.episode, ep.id != ep.mediaID,
              introSkippedFor != ep.id else { return nil }
        let pos = engine.position
        if let seg = engine.introSegment {
            guard pos >= seg.start - 3, pos < seg.end - 1 else { return nil }
            let left = CGFloat(min(max((seg.end - pos) / max(seg.end - seg.start, 1), 0), 1))
            return IntroPlan(seekTo: seg.end, remaining: left,
                             detail: "\(seg.source) · +\(max(Int((seg.end - pos).rounded()), 1))s")
        }
        guard engine.skipLookupDone, introWindow > 0, pos >= 1, pos < Double(introWindow) else { return nil }
        let left = CGFloat(min(max(1 - pos / Double(introWindow), 0), 1))
        return IntroPlan(seekTo: nil, remaining: left, detail: "+\(introSeconds)s")
    }

    private var showIntroSkip: Bool { introPlan != nil }

    private static let introDismissDistance: CGFloat = 70

    @ViewBuilder private var introSkipOverlay: some View {
        if let plan = introPlan, let ep = engine.episode {
            // Swipe right (toward the edge it sits on) to hide it; the button follows the finger and fades.
            let pull = introDrag > 0 ? introDrag : introDrag * 0.15   // slight rubber band the other way
            let fade = 1 - min(max(introDrag, 0) / 160, 1) * 0.85
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    introSkipLabel(plan)
                        .scaleEffect(introPressed && abs(introDrag) < 10 ? 0.95 : 1)
                        .offset(x: pull)
                        .opacity(fade)
                        .contentShape(Capsule())
                        .gesture(introGesture(for: ep, plan: plan))
                        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: introPressed)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Skip intro")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { skipIntro(ep, plan: plan) }
                        .accessibilityAction(named: "Hide") { hideIntro(ep) }
                }
            }
            .padding(.trailing, 28)
            .padding(.bottom, showControls ? 96 : 36)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private func introSkipLabel(_ plan: IntroPlan) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(LinearGradient(colors: [theme.fab, theme.accent],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "forward.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Skip Intro")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Text(plan.detail)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.65))
                    .monospacedDigit()
            }
            Image(systemName: "chevron.compact.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(introArmed ? 0.9 : 0.3))
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.45))
            }
        )
        .overlay(alignment: .bottom) {
            // Thin countdown: how much of the intro window is left.
            GeometryReader { geo in
                Capsule()
                    .fill(theme.soft.opacity(0.9))
                    .frame(width: geo.size.width * plan.remaining, height: 2.5)
                    .animation(.linear(duration: 0.25), value: plan.remaining)
            }
            .frame(height: 2.5)
            .padding(.horizontal, 18)
            .padding(.bottom, 3)
        }
        .overlay(
            Capsule().stroke(
                LinearGradient(colors: [theme.accent.opacity(introArmed ? 0.4 : 0.95), .white.opacity(0.15)],
                               startPoint: .leading, endPoint: .trailing),
                lineWidth: 1.2)
        )
        .shadow(color: theme.accent.opacity(0.25), radius: 10, y: 3)
        .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
    }

    /// One gesture for tap and swipe: a quick touch skips, a swipe right hides the button for this episode.
    private func introGesture(for ep: Episode, plan: IntroPlan) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                introPressed = true
                guard abs(v.translation.width) > 6 || introDrag != 0 else { return }
                introDrag = v.translation.width
                let armed = v.translation.width > Self.introDismissDistance
                if armed != introArmed {
                    introArmed = armed
                    if armed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }
            }
            .onEnded { v in
                introPressed = false
                let dx = v.translation.width
                let isTap = abs(dx) < 10 && abs(v.translation.height) < 10
                if isTap {
                    skipIntro(ep, plan: plan)
                } else if dx > Self.introDismissDistance || v.predictedEndTranslation.width > 180 {
                    hideIntro(ep)
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { introDrag = 0 }
                }
                introArmed = false
            }
    }

    private func skipIntro(_ ep: Episode, plan: IntroPlan) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let end = plan.seekTo { engine.seek(to: end) } else { engine.skip(by: Double(introSeconds)) }
        introSkippedFor = ep.id
        resetIntroDrag()
    }

    private func hideIntro(_ ep: Episode) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeOut(duration: 0.22)) { introDrag = 260 }
        introSkippedFor = ep.id   // hidden for the rest of this episode
        resetIntroDrag()
    }

    /// Puts the drag back to 0 once the button has left, so the next episode starts clean.
    private func resetIntroDrag() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            introDrag = 0
            introPressed = false
            introArmed = false
        }
    }

    // MARK: Up Next card (credits / outro)

    private struct UpNextPlan {
        let next: Episode
        let remaining: CGFloat   // 1 → 0 countdown line across the outro window
    }

    /// Netflix-style card over the outro. With credits timestamps (TheIntroDB) it shows exactly during
    /// the credits; with none, it appears over the last `upNextFallbackTail` seconds once the lookup is done.
    private var upNextPlan: UpNextPlan? {
        guard !showOptions, !hudSuppressed, !boosting, failureMessage == nil, !isBusy,
              engine.state == .playing, engine.autoPlayNext,
              let ep = engine.episode, ep.id != ep.mediaID,
              let next = engine.nextEpisode, upNextDismissedFor != ep.id else { return nil }
        let pos = engine.position
        if let credits = engine.skipMarks.credits, pos >= credits.start - 2, pos < credits.end {
            let left = CGFloat(min(max((credits.end - pos) / max(credits.end - credits.start, 1), 0), 1))
            return UpNextPlan(next: next, remaining: left)
        }
        guard engine.skipLookupDone, engine.duration > Self.upNextFallbackTail + 15 else { return nil }
        let tailStart = engine.duration - Self.upNextFallbackTail
        guard pos >= tailStart, pos < engine.duration - 2 else { return nil }
        return UpNextPlan(next: next, remaining: CGFloat(min(max((engine.duration - pos) / Self.upNextFallbackTail, 0), 1)))
    }

    private var showUpNext: Bool { upNextPlan != nil }

    @ViewBuilder private var upNextOverlay: some View {
        if let plan = upNextPlan, let ep = engine.episode {
            // Swipe right to dismiss for this episode; the card follows the finger and fades.
            let pull = upNextDrag > 0 ? upNextDrag : upNextDrag * 0.15
            let fade = 1 - min(max(upNextDrag, 0) / 180, 1) * 0.85
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    upNextCard(plan)
                        .scaleEffect(upNextPressed && abs(upNextDrag) < 10 ? 0.96 : 1)
                        .offset(x: pull)
                        .opacity(fade)
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .gesture(upNextGesture(for: ep, plan: plan))
                        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: upNextPressed)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Up next: season \(plan.next.season) episode \(plan.next.number)")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { playUpNext(plan) }
                        .accessibilityAction(named: "Hide") { dismissUpNext(ep) }
                }
            }
            // Above the Skip Intro slot / the controls bar; never overlaps them.
            .padding(.trailing, 28)
            .padding(.bottom, showControls ? 190 : 110)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private func upNextCard(_ plan: UpNextPlan) -> some View {
        let next = plan.next
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("UP NEXT")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1.5)
                    .foregroundColor(theme.soft)
                Spacer(minLength: 0)
                // The episode can be cleared (player closing) between render and tap: never force-unwrap it.
                Button { if let ep = engine.episode { dismissUpNext(ep) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            Text("S\(next.season) · E\(next.number) · \(next.title)")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                    Text("Play Now")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(theme.accent))
                Text("swipe to dismiss")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.55))
            }
        }
        .padding(12)
        .frame(width: 250)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.45)))
        )
        .overlay(alignment: .bottom) {
            // Thin countdown across the outro window.
            GeometryReader { geo in
                Capsule()
                    .fill(theme.soft.opacity(0.9))
                    .frame(width: geo.size.width * plan.remaining, height: 2.5)
                    .animation(.linear(duration: 0.25), value: plan.remaining)
            }
            .frame(height: 2.5)
            .padding(.horizontal, 14)
            .padding(.bottom, 4)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LinearGradient(colors: [theme.accent.opacity(0.7), .white.opacity(0.12)],
                                       startPoint: .leading, endPoint: .trailing), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }

    private func upNextGesture(for ep: Episode, plan: UpNextPlan) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                upNextPressed = true
                guard abs(v.translation.width) > 6 || upNextDrag != 0 else { return }
                upNextDrag = v.translation.width
            }
            .onEnded { v in
                upNextPressed = false
                let dx = v.translation.width
                let isTap = abs(dx) < 10 && abs(v.translation.height) < 10
                if isTap {
                    playUpNext(plan)
                } else if dx > 70 || v.predictedEndTranslation.width > 180 {
                    dismissUpNext(ep)
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { upNextDrag = 0 }
                }
            }
    }

    private func playUpNext(_ plan: UpNextPlan) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        upNextDismissedFor = plan.next.id   // don't re-show it while the next episode loads
        engine.playNext()
    }

    private func dismissUpNext(_ ep: Episode) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeOut(duration: 0.22)) { upNextDrag = 300 }
        upNextDismissedFor = ep.id   // dismissed for the rest of this episode
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            upNextDrag = 0
            upNextPressed = false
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
                    marks: engine.skipMarks.timeline,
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
            // Aspect ratio cycles Fit / Fill / 16:9 / 4:3; the other icon opens PlayerOptionsPanel (Episodes is a tab inside it).
            HStack(spacing: 4) {
                downloadButton
                roundButton("aspectratio") { cycleAspect() }
                roundButton("slider.horizontal.3") { optionsTab = .sources; showOptions = true }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    // MARK: Download

    /// Shown for direct-file streams (and for an episode that's already downloaded). Tap: start / pause / resume.
    @ViewBuilder private var downloadButton: some View {
        let manager = DownloadManager.shared
        if let ep = engine.episode {
            let record = manager.record(scope: engine.progressScope, episodeID: ep.id)
            let source = engine.source.flatMap { DownloadManager.canDownload($0) ? $0 : nil }
            if record != nil || source != nil {
                roundButton(downloadSymbol(record)) { tapDownload(ep, record: record, source: source) }
                    .accessibilityLabel(record?.state == .done ? "Downloaded" : "Download")
            }
        }
    }

    private func downloadSymbol(_ r: DownloadRecord?) -> String {
        switch r?.state {
        case .done: return "checkmark.circle.fill"
        case .downloading: return "arrow.down.circle.dotted"
        case .paused: return "arrow.down.to.line.circle"
        case .failed: return "exclamationmark.circle"
        case nil: return "arrow.down.circle"
        }
    }

    private func tapDownload(_ ep: Episode, record: DownloadRecord?, source: StreamSource?) {
        let manager = DownloadManager.shared
        let message: String
        switch record?.state {
        case .done:
            message = "Downloaded"
        case .downloading:
            if let record { manager.pause(record.id) }
            message = "Download paused"
        case .paused, .failed:
            if let record, let source, source.url != record.sourceURL {
                manager.start(ep, source: source, scope: engine.progressScope, showName: hub.playingTitle,
                              poster: nil, thumbnail: ep.thumbnail ?? hub.playingBackdrop)
            } else if let record {
                manager.resume(record.id)
            }
            message = "Downloading"
        case nil:
            guard let source else { return }
            manager.start(ep, source: source, scope: engine.progressScope, showName: hub.playingTitle,
                          poster: nil, thumbnail: ep.thumbnail ?? hub.playingBackdrop)
            message = "Downloading · Library › Downloads"
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        aspectFlash = message
        aspectTask?.cancel()
        aspectTask = Task {
            try? await Task.sleep(for: .milliseconds(1600))
            if !Task.isCancelled { aspectFlash = nil }
        }
        interact()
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
            .shadow(color: .black.opacity(0.75), radius: 4)   // stays readable over the clear backdrop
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
                    pill("Retry", primary: true) {
                        engine.retry()   // plugin / custom stream: same link; otherwise re-resolves the episode
                    }
                    pill("Close", primary: false) { hub.closePlayer() }
                }
            }
        }
    }

    private var statusText: String {
        switch engine.state {
        case .starting(let server): return "Starting \(server)…"
        case .reconnecting(let attempt, let total): return "Reconnecting… \(attempt)/\(total)"
        case .waitingForNetwork: return "Waiting for network…"
        default: return "Finding streams…"
        }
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
