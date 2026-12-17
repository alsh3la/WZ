//
//  NextEpisodeOverlayView.swift
//  RS Infinity
//
//  Created by rs on 14/06/2026.
//


//
//  VLCPlayer+NextEpisode.swift
//  RS Infinity
//
//  Netflix / Apple TV-style "Next Episode" overlay for VLCPlayerViewController.
//
//  ┌──────────────────────────────────────────────────────────────────┐
//  │  HOW IT WORKS                                                    │
//  │                                                                  │
//  │  1. Add two new public properties to VLCPlayerViewController:    │
//  │       var nextEpisodeURL:   URL?                                 │
//  │       var nextEpisodeTitle: String?                              │
//  │       var onNextEpisode:    (() -> Void)?  ← optional callback  │
//  │                                                                  │
//  │  2. With 10 seconds left in the file, the overlay fades in       │
//  │     from the bottom-right corner (Netflix style).                │
//  │                                                                  │
//  │  3. A 10-second countdown ring auto-advances to the next         │
//  │     episode unless the user taps "Cancel".                       │
//  │                                                                  │
//  │  4. When the video naturally ends (.ended state) and no manual   │
//  │     action was taken, it switches instantly via switchToURL().   │
//  │                                                                  │
//  │  5. The overlay fades out cleanly on tap, on cancel, on seek     │
//  │     backward, and on manual dismiss.                             │
//  └──────────────────────────────────────────────────────────────────┘

import UIKit

// MARK: - NextEpisodeOverlayView

/// Netflix-style "Next Episode" overlay shown during the final portion of an episode.
final class NextEpisodeOverlayView: UIView {

    // ── Public callbacks ──────────────────────────────────────────────
    var onPlayNow: (() -> Void)?
    var onCancel:  (() -> Void)?

    // ── Accent (black player UI: white ring / label) ──────────────────
    private static let accentRed = UIColor.white

    // ── UI ────────────────────────────────────────────────────────────

    private let cardView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(white: 0.02, alpha: 0.92)
        v.layer.cornerRadius = 24
        v.layer.cornerCurve  = .continuous
        v.layer.borderColor  = UIColor(white: 1, alpha: 0.10).cgColor
        v.layer.borderWidth  = 1
        v.clipsToBounds      = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// Subtle top-edge shine — gives the card that premium Netflix glass feel.
    private let shineView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let nextEpisodeLabel: UILabel = {
        let l = UILabel()
        l.text      = "UP NEXT"
        l.font      = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = UIColor(white: 1, alpha: 0.7)
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font          = .systemFont(ofSize: 14, weight: .semibold)
        l.textColor     = .white
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let playButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = PlayerTheme.surface
        cfg.baseForegroundColor = .white
        cfg.background.strokeColor = PlayerTheme.edge
        cfg.background.strokeWidth = 1
        cfg.cornerStyle         = .capsule
        cfg.imagePadding        = 6
        cfg.contentInsets       = NSDirectionalEdgeInsets(
            top: 8, leading: 16, bottom: 8, trailing: 16)
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = UIFont.systemFont(ofSize: 13, weight: .bold)
                return a
            }
        let btn = UIButton(configuration: cfg)
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }()

    private let cancelButton: UIButton = {
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = UIColor(white: 1, alpha: 0.60)
        cfg.contentInsets       = NSDirectionalEdgeInsets(
            top: 8, leading: 12, bottom: 8, trailing: 12)
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = UIFont.systemFont(ofSize: 12, weight: .medium)
                return a
            }
        let btn = UIButton(configuration: cfg)
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }()

    // ── Countdown ring ────────────────────────────────────────────────

    private let ringTrack: CAShapeLayer = {
        let l = CAShapeLayer()
        l.strokeColor = UIColor(white: 1, alpha: 0.15).cgColor
        l.fillColor   = UIColor.clear.cgColor
        l.lineWidth   = 2.5
        return l
    }()

    private let ringFill: CAShapeLayer = {
        let l = CAShapeLayer()
        l.strokeColor    = accentRed.cgColor      // Netflix red ring
        l.fillColor      = UIColor.clear.cgColor
        l.lineWidth      = 2.5
        l.lineCap        = .round
        l.strokeStart    = 0
        l.strokeEnd      = 1          // starts full, drains to 0
        return l
    }()

    private let countdownLabel: UILabel = {
        let l = UILabel()
        l.font          = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        l.textColor     = .white
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let ringContainer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    // ── Separator ─────────────────────────────────────────────────────

    private let separatorView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(white: 1, alpha: 0.08)
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    // ── Countdown state ───────────────────────────────────────────────
    private var countdownTimer: Timer?
    private var secondsLeft: Int = 20
    /// Length of the countdown. Normally 20s, but clamped shorter by
    /// `configure(title:countdownSeconds:)` when less than 20s of the
    /// video actually remains, so the ring/timer never outlives playback.
    private var totalSeconds: Int = 20

    // ── Init ──────────────────────────────────────────────────────────

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        alpha     = 0
        transform = CGAffineTransform(translationX: 50, y: 0)
                        .scaledBy(x: 0.9, y: 0.9)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Setup ─────────────────────────────────────────────────────────

    private func setup() {
        addSubview(cardView)

        let content = cardView

        // Ring container — fixed size so CAShapeLayers size correctly
        ringContainer.layer.addSublayer(ringTrack)
        ringContainer.layer.addSublayer(ringFill)
        ringContainer.addSubview(countdownLabel)
        content.addSubview(ringContainer)

        // Shine gradient (drawn in layoutSubviews)
        content.addSubview(shineView)

        content.addSubview(nextEpisodeLabel)
        content.addSubview(titleLabel)
        content.addSubview(separatorView)
        content.addSubview(playButton)
        content.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor),

            // Ring — top-right of card
            ringContainer.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            ringContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            ringContainer.widthAnchor.constraint(equalToConstant: 44),
            ringContainer.heightAnchor.constraint(equalToConstant: 44),

            countdownLabel.centerXAnchor.constraint(equalTo: ringContainer.centerXAnchor),
            countdownLabel.centerYAnchor.constraint(equalTo: ringContainer.centerYAnchor),

            // Shine — top edge strip
            shineView.topAnchor.constraint(equalTo: content.topAnchor),
            shineView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            shineView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            shineView.heightAnchor.constraint(equalToConstant: 1),

            // "Next Episode" label — top-left
            nextEpisodeLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            nextEpisodeLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            nextEpisodeLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: ringContainer.leadingAnchor, constant: -10),

            // Episode title
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: nextEpisodeLabel.bottomAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: ringContainer.leadingAnchor, constant: -10),
            titleLabel.bottomAnchor.constraint(
                lessThanOrEqualTo: ringContainer.bottomAnchor),

            // Separator
            separatorView.topAnchor.constraint(equalTo: ringContainer.bottomAnchor, constant: 10),
            separatorView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            separatorView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            separatorView.heightAnchor.constraint(equalToConstant: 0.5),

            // Play button
            playButton.topAnchor.constraint(
                equalTo: separatorView.bottomAnchor, constant: 10),
            playButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            playButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            // Cancel button
            cancelButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor),
            cancelButton.leadingAnchor.constraint(
                equalTo: playButton.trailingAnchor, constant: 8),
        ])

        playButton.addTarget(self, action: #selector(playTapped),   for: .touchUpInside)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Size the CAShapeLayers to the ring container's actual frame
        let r = ringContainer.bounds
        let center = CGPoint(x: r.midX, y: r.midY)
        let radius = (min(r.width, r.height) - 4) / 2
        let path = UIBezierPath(
            arcCenter: center, radius: radius,
            startAngle: -.pi / 2, endAngle: .pi * 1.5,
            clockwise: true).cgPath
        ringTrack.path = path
        ringFill.path  = path

        // Shine gradient
        shineView.layer.sublayers?.removeAll()
        let grad = CAGradientLayer()
        grad.frame = shineView.bounds
        grad.colors = [
            UIColor(white: 1, alpha: 0.0).cgColor,
            UIColor(white: 1, alpha: 0.12).cgColor,
            UIColor(white: 1, alpha: 0.0).cgColor
        ]
        grad.locations = [0, 0.5, 1]
        grad.startPoint = CGPoint(x: 0, y: 0.5)
        grad.endPoint   = CGPoint(x: 1, y: 0.5)
        shineView.layer.addSublayer(grad)
    }

    // ── Public API ────────────────────────────────────────────────────

    /// Configures the card with the next episode title and starts the countdown.
    /// - Parameter countdownSeconds: How long the auto-advance countdown runs.
    ///   Defaults to 20s, but callers should pass a shorter value (clamped to
    ///   the video's actual remaining time) so the countdown can never run
    ///   past the point the video naturally ends.
    func configure(title: String, countdownSeconds: Int = 20) {
        titleLabel.text = title
        totalSeconds = max(3, countdownSeconds)   // keep a sane minimum so it's not instant
        updatePlayButton(seconds: totalSeconds)
        secondsLeft = totalSeconds
        ringFill.strokeEnd = 1.0
        countdownLabel.text = "\(totalSeconds)"
    }

    /// Fades the card in with a spring slide from the right.
    func show(in parent: UIView) {
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            trailingAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.bottomAnchor, constant: -88),
            widthAnchor.constraint(equalToConstant: 260),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        parent.layoutIfNeeded()

        UIView.animate(
            withDuration: 0.45,
            delay: 0,
            usingSpringWithDamping: 0.75,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.alpha     = 1
            self.transform = .identity
        }

        startCountdown()
    }

    /// Fades the card out and removes it from its superview.
    func hide(completion: (() -> Void)? = nil) {
        stopCountdown()
        UIView.animate(
            withDuration: 0.30,
            delay: 0,
            usingSpringWithDamping: 1.0,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.alpha     = 0
            self.transform = CGAffineTransform(translationX: 50, y: 0)
                                .scaledBy(x: 0.9, y: 0.9)
        } completion: { _ in
            self.removeFromSuperview()
            completion?()
        }
    }

    // ── Countdown ─────────────────────────────────────────────────────

    private func startCountdown() {
        stopCountdown()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    private func tick() {
        secondsLeft -= 1
        countdownLabel.text = "\(max(0, secondsLeft))"
        updatePlayButton(seconds: secondsLeft)

        // Animate ring drain
        let fraction = CGFloat(secondsLeft) / CGFloat(totalSeconds)
        let anim = CABasicAnimation(keyPath: "strokeEnd")
        anim.fromValue  = ringFill.presentation()?.strokeEnd ?? ringFill.strokeEnd
        anim.toValue    = fraction
        anim.duration   = 0.9
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ringFill.strokeEnd = fraction
        ringFill.add(anim, forKey: "drain")

        if secondsLeft <= 0 {
            stopCountdown()
            onPlayNow?()    // auto-advance
        }
    }

    private func updatePlayButton(seconds: Int) {
        var cfg = playButton.configuration ?? .filled()
        let sym = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        cfg.image = UIImage(systemName: "play.fill", withConfiguration: sym)
        cfg.title = "Play Next  (\(max(0, seconds))s)"
        playButton.configuration = cfg

        var canCfg = cancelButton.configuration ?? .plain()
        canCfg.title = "Cancel"
        cancelButton.configuration = canCfg
    }

    // ── Actions ───────────────────────────────────────────────────────

    @objc private func playTapped() {
        stopCountdown()
        onPlayNow?()
    }

    @objc private func cancelTapped() {
        stopCountdown()
        onCancel?()
    }
}

// MARK: - VLCPlayerViewController + Next Episode

extension VLCPlayerViewController {

    // ── Overlay trigger ───────────────────────────────────────────────

    /// How many seconds before the video's true end the overlay should
    /// appear. Trigger + countdown are the same 10s window now — the card
    /// shows up with 10s left and counts straight down to auto-advance.
    private static let nextEpisodeLeadSeconds: Int32 = 10

    /// Minimum real elapsed playback time (ms) before the overlay is even
    /// considered. `mediaPlayer.time` / `remainingTime` are not guaranteed
    /// to be settled the instant playback starts — VLCKit needs a few ticks
    /// to converge after `.play()`, and right after `switchToURL()` they can
    /// still briefly reflect the episode just switched *away* from. Since
    /// that previous episode had just triggered this exact overlay (10s
    /// left), any misread in that first window reads as "already near the
    /// end" of the new episode too. Requiring a few real seconds of elapsed
    /// playback rules out both cases without needing to know *why* VLCKit's
    /// values were transiently wrong.
    private static let minElapsedMsBeforeOverlayEligible: Int32 = 3000

    /// Call this from `displayTick()` every frame.
    ///
    /// Fires off the *absolute* time remaining (not a fixed % of the file)
    /// so the overlay reliably shows up with exactly 10s left no matter how
    /// long the video is.
    func tickNextEpisodeOverlay() {
        guard nextEpisodeURL != nil else { return }
        guard !nextEpisodeOverlayShown else { return }

        let durationMs = mediaPlayer.media?.length.intValue ?? 0

        guard durationMs > 0 else {
            // Duration not known yet (media still opening/buffering) —
            // nothing sensible to trigger off of, so wait for the next tick.
            return
        }

        let currentMs = mediaPlayer.time.intValue
        guard currentMs >= Self.minElapsedMsBeforeOverlayEligible else { return }

        // VLC reports remainingTime as a negative offset from now to the end.
        let remainingMs = abs(mediaPlayer.remainingTime?.intValue ?? Int32(durationMs))
        let remainingSeconds = remainingMs / 1000

        // Sanity check: remainingTime should roughly agree with
        // (duration - currentTime). If it's wildly off, one of the two
        // values hasn't caught up to the current item yet — wait rather
        // than trust a reading that's internally inconsistent.
        let expectedRemainingMs = max(0, durationMs - currentMs)
        guard abs(Int(remainingMs) - Int(expectedRemainingMs)) < 4000 else { return }

        guard remainingSeconds <= Self.nextEpisodeLeadSeconds else { return }

        nextEpisodeOverlayShown = true
        showNextEpisodeOverlay(remainingSeconds: remainingSeconds)
    }

    // ── Show ──────────────────────────────────────────────────────────

    private func showNextEpisodeOverlay(remainingSeconds: Int32 = 20) {
        // Don't double-show
        guard nextEpisodeOverlayView == nil else { return }

        let title = nextEpisodeTitle
            ?? nextEpisodeURL?.deletingPathExtension().lastPathComponent
            ?? "Next Episode"

        // Leave a 1s buffer so the countdown finishes a beat before the
        // video's actual .ended state fires, instead of racing it.
        let countdown = max(3, Int(remainingSeconds) - 1)

        let card = NextEpisodeOverlayView()
        card.configure(title: title, countdownSeconds: countdown)
        nextEpisodeOverlayView = card

        card.onPlayNow = { [weak self] in
            self?.handleNextEpisodePlayNow()
        }
        card.onCancel = { [weak self] in
            self?.handleNextEpisodeCancel()
        }

        card.show(in: view)

        // Keep controls hidden behind the card — don't let the normal
        // auto-hide timer interfere while the card is visible.
        controlsPinned = false   // allow normal hide so controls recede
        hideControls()
    }

    // ── Hide ──────────────────────────────────────────────────────────

    func hideNextEpisodeOverlay(then completion: (() -> Void)? = nil) {
        nextEpisodeOverlayView?.hide(completion: completion)
        nextEpisodeOverlayView = nil
    }

    // ── Actions ───────────────────────────────────────────────────────

    private func handleNextEpisodePlayNow() {
        guard let url = nextEpisodeURL else { return }
        guard !isDismissing else { return }   // ← Bug 3 fix: skip if player is already closing
        hideNextEpisodeOverlay {
            self.advanceToNextEpisode(url: url)
        }
    }

    private func handleNextEpisodeCancel() {
        hideNextEpisodeOverlay()
        // Resume normal control-hide behaviour
        showControls()
    }

    /// Called when the video ends naturally (.ended state) and a next
    /// episode is queued — skips the dismiss and loads the next file.
    func advanceToNextEpisode() {
        guard let url = nextEpisodeURL else { return }
        hideNextEpisodeOverlay()
        advanceToNextEpisode(url: url)
    }

    private func advanceToNextEpisode(url: URL) {
        // Reset overlay state for the new episode
        nextEpisodeOverlayShown = false
        nextEpisodeOverlayView  = nil

        // Notify the library so it can update lastPlayed / progress
        onNextEpisode?()

        // Clear next-episode slot — the library will re-set it if
        // there is a further episode after this one.
        nextEpisodeURL   = nil
        nextEpisodeTitle = nil

        // Brief black flash between episodes (like Netflix)
        flashTransition {
            // switchToURL already handles: savePosition, stopTimers,
            // mediaPlayer.stop(), load new media, play(), showControls()
            self.switchToURL(url)
        }
    }

    // ── Episode transition flash ──────────────────────────────────────

    /// Fades to black for 0.25 s then calls `body`, giving a clean
    /// cut between episodes without an abrupt jump.
    private func flashTransition(body: @escaping () -> Void) {
        let flash = UIView()
        flash.backgroundColor = .black
        flash.alpha = 0
        flash.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(flash)
        NSLayoutConstraint.activate([
            flash.topAnchor.constraint(equalTo: view.topAnchor),
            flash.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            flash.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            flash.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        UIView.animate(withDuration: 0.22) {
            flash.alpha = 1
        } completion: { _ in
            body()
            UIView.animate(withDuration: 0.30, delay: 0.15) {
                flash.alpha = 0
            } completion: { _ in
                flash.removeFromSuperview()
            }
        }
    }

    // ── Seek-back should hide the overlay ────────────────────────────

    /// Call this when the user seeks backward out of the "last 10 seconds"
    /// window to dismiss the overlay (they clearly want to re-watch part
    /// of the current episode). Mirrors the same absolute-time window used
    /// by `tickNextEpisodeOverlay()` so both stay in sync regardless of
    /// video length.
    func handleSeekDidChangeForNextEpisode() {
        guard nextEpisodeOverlayView != nil else { return }

        let durationMs = mediaPlayer.media?.length.intValue ?? 0
        let remainingMs = abs(mediaPlayer.remainingTime?.intValue ?? Int32(durationMs))
        let remainingSeconds = remainingMs / 1000

        if remainingSeconds > Self.nextEpisodeLeadSeconds {
            nextEpisodeOverlayShown = false   // allow re-trigger
            hideNextEpisodeOverlay()
            showControls()
        }
    }
}

// MARK: - Associated object storage
//
// Because Swift extensions can't add stored properties we use
// associated objects for the three new state variables.
// These feel like normal properties at the call site.

private var _nextEpisodeURLKey:         UInt8 = 0
private var _nextEpisodeTitleKey:       UInt8 = 0
private var _nextEpisodeCallbackKey:    UInt8 = 0
private var _nextEpisodeOverlayViewKey: UInt8 = 0
private var _nextEpisodeOverlayShownKey:UInt8 = 0
private var _onNextEpisodeKey:          UInt8 = 0

extension VLCPlayerViewController {

    /// URL of the episode to auto-play after this one.
    var nextEpisodeURL: URL? {
        get { objc_getAssociatedObject(self, &_nextEpisodeURLKey) as? URL }
        set { objc_setAssociatedObject(self, &_nextEpisodeURLKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Human-readable title shown in the "Up Next" card.
    var nextEpisodeTitle: String? {
        get { objc_getAssociatedObject(self, &_nextEpisodeTitleKey) as? String }
        set { objc_setAssociatedObject(self, &_nextEpisodeTitleKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }

    /// Fired when the player actually switches to the next episode.
    /// Wire this to update lastPlayed / progress in the library.
    var onNextEpisode: (() -> Void)? {
        get { objc_getAssociatedObject(self, &_onNextEpisodeKey) as? () -> Void }
        set { objc_setAssociatedObject(self, &_onNextEpisodeKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }

    /// The live overlay card (nil when hidden).
    fileprivate var nextEpisodeOverlayView: NextEpisodeOverlayView? {
        get { objc_getAssociatedObject(self, &_nextEpisodeOverlayViewKey) as? NextEpisodeOverlayView }
        set { objc_setAssociatedObject(self, &_nextEpisodeOverlayViewKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// True once the overlay has been shown for the current file,
    /// preventing it from re-appearing if the user seeks back and forth.
    var nextEpisodeOverlayShown: Bool {
        get { (objc_getAssociatedObject(self, &_nextEpisodeOverlayShownKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &_nextEpisodeOverlayShownKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

