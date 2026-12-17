//
//  ResumePlaybackOverlayView.swift
//  RS Infinity
//
//  Created by rs on 11/07/2026.
//


//
//  ResumePlaybackOverlayView.swift
//  RS Infinity
//
//  Netflix-style "Resume Playback?" overlay for VLCPlayerViewController.
//  Same dark-glass card language as NextEpisodeOverlayView, but presented
//  as a centered, dimmed modal instead of a bottom-right corner card,
//  since this is a blocking decision (Resume / Start Over) rather than
//  an auto-advancing countdown.
//
//  ┌──────────────────────────────────────────────────────────────────┐
//  │  HOW IT WORKS                                                    │
//  │                                                                  │
//  │  1. Replaces the old UIAlertController-based "Resume Playback?"  │
//  │     prompt in mediaPlayerStateChanged's .playing case.           │
//  │                                                                  │
//  │  2. Call showResumePlaybackOverlay(position:timestamp:) instead  │
//  │     of building a UIAlertController.                             │
//  │                                                                  │
//  │  3. "Resume" seeks to the saved position and plays.              │
//  │     "Start Over" clears the saved position and plays from 0.     │
//  └──────────────────────────────────────────────────────────────────┘

import UIKit

// MARK: - ResumePlaybackOverlayView

/// Netflix-style "Resume Playback?" prompt — dark glass card, centered,
/// with a dimmed backdrop behind it.
final class ResumePlaybackOverlayView: UIView {

    // ── Public callbacks ──────────────────────────────────────────────
    var onResume:    (() -> Void)?
    var onStartOver: (() -> Void)?

    // ── Netflix Accent ────────────────────────────────────────────────
    private static let accentRed = UIColor(red: 0.898, green: 0.039, blue: 0.082, alpha: 1.0) // #E50914

    // ── Backdrop ──────────────────────────────────────────────────────

    private let backdropView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(white: 0, alpha: 0.55)
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    // ── Card ──────────────────────────────────────────────────────────

    private let cardView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(white: 0.06, alpha: 0.97)
        v.layer.cornerRadius = 16
        v.layer.cornerCurve  = .continuous
        v.layer.borderColor  = UIColor(white: 1, alpha: 0.08).cgColor
        v.layer.borderWidth  = 0.5
        v.clipsToBounds      = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// Subtle top-edge shine — same premium Netflix glass feel as NextEpisodeOverlayView.
    private let shineView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let iconView: UIImageView = {
        let sym = UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
        let iv = UIImageView(image: UIImage(systemName: "arrow.counterclockwise.circle.fill",
                                             withConfiguration: sym))
        iv.tintColor = accentRed
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let resumeLabel: UILabel = {
        let l = UILabel()
        l.text      = "RESUME PLAYBACK"
        l.font      = .systemFont(ofSize: 11, weight: .bold)
        l.textColor = accentRed
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font          = .systemFont(ofSize: 17, weight: .semibold)
        l.textColor     = .white
        l.numberOfLines = 2
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let separatorView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(white: 1, alpha: 0.08)
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let resumeButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = .white
        cfg.baseForegroundColor = .black
        cfg.cornerStyle         = .capsule
        cfg.imagePadding        = 6
        cfg.contentInsets       = NSDirectionalEdgeInsets(
            top: 12, leading: 20, bottom: 12, trailing: 20)
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = UIFont.systemFont(ofSize: 15, weight: .bold)
                return a
            }
        let sym = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        cfg.image = UIImage(systemName: "play.fill", withConfiguration: sym)
        cfg.title = "Resume"
        let btn = UIButton(configuration: cfg)
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }()

    private let startOverButton: UIButton = {
        var cfg = UIButton.Configuration.plain()
        cfg.baseForegroundColor = UIColor(white: 1, alpha: 0.65)
        cfg.contentInsets       = NSDirectionalEdgeInsets(
            top: 12, leading: 20, bottom: 12, trailing: 20)
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = UIFont.systemFont(ofSize: 14, weight: .medium)
                return a
            }
        cfg.title = "Start Over"
        let btn = UIButton(configuration: cfg)
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }()

    // ── Init ──────────────────────────────────────────────────────────

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        alpha = 0
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Setup ─────────────────────────────────────────────────────────

    private func setup() {
        addSubview(backdropView)
        addSubview(cardView)

        let content = cardView
        content.addSubview(shineView)
        content.addSubview(iconView)
        content.addSubview(resumeLabel)
        content.addSubview(titleLabel)
        content.addSubview(separatorView)
        content.addSubview(resumeButton)
        content.addSubview(startOverButton)

        // Card starts slightly scaled down + faded, like NextEpisodeOverlayView's slide-in.
        cardView.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)

        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

            cardView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardView.widthAnchor.constraint(equalToConstant: 300),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            // Shine — top edge strip
            shineView.topAnchor.constraint(equalTo: content.topAnchor),
            shineView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            shineView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            shineView.heightAnchor.constraint(equalToConstant: 1),

            // Icon
            iconView.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            iconView.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 32),
            iconView.heightAnchor.constraint(equalToConstant: 32),

            // "RESUME PLAYBACK" label
            resumeLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 10),
            resumeLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            resumeLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            // Timestamp title
            titleLabel.topAnchor.constraint(equalTo: resumeLabel.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            // Separator
            separatorView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 20),
            separatorView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            separatorView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            separatorView.heightAnchor.constraint(equalToConstant: 0.5),

            // Resume button — full width capsule
            resumeButton.topAnchor.constraint(equalTo: separatorView.bottomAnchor, constant: 16),
            resumeButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            resumeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            // Start Over button — full width, below Resume
            startOverButton.topAnchor.constraint(equalTo: resumeButton.bottomAnchor, constant: 6),
            startOverButton.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            startOverButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])

        resumeButton.addTarget(self, action: #selector(resumeTapped), for: .touchUpInside)
        startOverButton.addTarget(self, action: #selector(startOverTapped), for: .touchUpInside)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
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

    /// Configures the card with the resume timestamp, e.g. "Continue from 12:34?"
    func configure(timestamp: String) {
        titleLabel.text = "Continue from \(timestamp)?"
    }

    /// Fades the backdrop in and springs the card up from a slight scale-down.
    func show(in parent: UIView) {
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: parent.topAnchor),
            leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
        backdropView.alpha = 0
        parent.layoutIfNeeded()

        UIView.animate(withDuration: 0.25) {
            self.alpha = 1
            self.backdropView.alpha = 1
        }
        UIView.animate(
            withDuration: 0.45,
            delay: 0,
            usingSpringWithDamping: 0.78,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.cardView.transform = .identity
        }
    }

    /// Fades the card + backdrop out and removes it from its superview.
    func hide(completion: (() -> Void)? = nil) {
        UIView.animate(
            withDuration: 0.25,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.alpha = 0
            self.cardView.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        } completion: { _ in
            self.removeFromSuperview()
            completion?()
        }
    }

    // ── Actions ───────────────────────────────────────────────────────

    @objc private func resumeTapped() {
        onResume?()
    }

    @objc private func startOverTapped() {
        onStartOver?()
    }
}

// MARK: - VLCPlayerViewController + Resume Playback

private var _resumeOverlayViewKey: UInt8 = 0

extension VLCPlayerViewController {

    /// The live resume-prompt card (nil when hidden).
    fileprivate var resumePlaybackOverlayView: ResumePlaybackOverlayView? {
        get { objc_getAssociatedObject(self, &_resumeOverlayViewKey) as? ResumePlaybackOverlayView }
        set { objc_setAssociatedObject(self, &_resumeOverlayViewKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Shows the Netflix-style "Resume Playback?" card in place of the old
    /// UIAlertController. Call this from `mediaPlayerStateChanged`'s
    /// `.playing` case instead of building a `UIAlertController`.
    ///
    /// - Parameters:
    ///   - position: The saved VLC `position` (0...1) to resume to.
    ///   - timestamp: Pre-formatted "h:mm:ss" / "m:ss" string for display.
    func showResumePlaybackOverlay(position: Float, timestamp: String) {
        guard resumePlaybackOverlayView == nil else { return }

        let card = ResumePlaybackOverlayView()
        card.configure(timestamp: timestamp)
        resumePlaybackOverlayView = card

        card.onResume = { [weak self] in
            guard let self else { return }
            self.hideResumePlaybackOverlay {
                self.seekTo(fraction: position)
                self.mediaPlayer.play()
            }
        }
        card.onStartOver = { [weak self] in
            guard let self else { return }
            self.hideResumePlaybackOverlay {
                self.clearSavedResumePosition()
                self.seekTo(ms: 0)
                self.mediaPlayer.play()
            }
        }

        card.show(in: view)
    }

    /// True while the Resume / Start Over card is on screen.
    var isShowingResumePrompt: Bool { resumePlaybackOverlayView != nil }

    /// Dismisses the resume-prompt card, if visible.
    func hideResumePlaybackOverlay(then completion: (() -> Void)? = nil) {
        resumePlaybackOverlayView?.hide(completion: completion)
        resumePlaybackOverlayView = nil
    }
}