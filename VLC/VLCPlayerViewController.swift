//
//  VLCPlayerViewController.swift
//  RS Infinity
//  v4 — 2D subtitle positioning: drag handle on player + free 2D picker in settings.
//
//  ▸ Glassmorphism control panels (UIVisualEffectView blur)
//  ▸ Spring animations for show/hide (no more linear fade lag)
//  ▸ Seek bar throttled to display link cadence (no main-thread flooding)
//  ▸ Pill-shaped seek label that tracks the thumb
//  ▸ Larger tap targets on all buttons
//  ▸ Haptic feedback on play/pause, skip, lock
//  ▸ Swipe-left/right → seek ±30 s with animated ripple
//  ▸ Swipe-up/down left  → brightness HUD
//  ▸ Swipe-up-down right → volume HUD
//  ▸ Single tap          → toggle controls
//  ▸ Double tap          → seek ±10 s
//  ▸ Sleep Timer, Aspect Ratio, Speed, Subtitles, PiP, AirPlay
//  ▸ Resume position via UserDefaults
//  ▸ SubtitleDragHandleView — 4-arrow pill, visible with controls, drag in X+Y live
//  ▸ SubtitlePositionPickerView — free 2D drag + 3×3 preset grid in settings sheet


import UIKit
import MobileVLCKit
import AVKit
import MediaPlayer  // for MPVolumeView / system volume
import Network      // NWPathMonitor: reconnect as soon as the network returns

/// UISlider with an enlarged, invisible touch target. A stock UISlider's
/// hit area is basically just its thumb — with a small thumb (~12pt) that's
/// well under Apple's 44pt minimum tap target, so quick/imprecise scrubs
/// often miss and feel "unresponsive". This expands the hit-test bounds
/// without changing anything visual.
final class SeekSlider: UISlider {
    /// How far beyond the visible bounds touches should still register.
    var touchAreaInsets = UIEdgeInsets(top: -16, left: 0, bottom: -16, right: 0)

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: touchAreaInsets).contains(point)
    }
}


// VLC text-renderer bridge removed — subtitles are now rendered by SubtitleOverlayView.


// MARK: - Aspect Ratio Enum
private enum AspectRatio: CaseIterable {
    case fit, fill, crop, stretch
    var label: String {
        switch self {
        case .fit:     return "Fit"
        case .fill:    return "Fill"
        case .crop:    return "Crop"
        case .stretch: return "Stretch"
        }
    }
    /// VLC aspect-ratio string (nil = default / fit)
    var vlcValue: String? {
        switch self {
        case .fit:     return nil
        case .fill:    return "0"   // VLC "Best Fit"
        case .crop:    return "16:9"
        case .stretch: return "4:3"
        }
    }
}

// MARK: - VLCPlayerViewController
final class VLCPlayerViewController: UIViewController {

    // MARK: - Public
    var mediaURL: URL
    var subtitleURL: URL?
    /// URL of the next episode to auto-play.

    
    /// Fired on every auto-save tick (every 10 s), on background, and on dismiss.
    /// `position` is 0.0 … 1.0. Wire this to drive the Continue Watching progress bar.
    var onPlaybackProgress: ((URL, Float) -> Void)?

    /// Fired when the episode is considered finished:
    ///   • VLC reports the `.ended` state, OR
    ///   • The user closes the player with position ≥ 0.90.
    /// Wire this to mark `episodeWatched = true` in the library.
    var onPlaybackFinished: ((URL) -> Void)?

    // MARK: - Browser hand-off (BrowserLocalPlayer.swift)

    /// Extra VLCMedia options applied to every media this player opens,
    /// e.g. ":http-referrer=…" / ":http-user-agent=…" for website videos.
    var mediaOptions: [String] = []
    /// Shown instead of the title parsed from the file name (web streams have meaningless names).
    var titleOverride: String?
    /// PiP is backed by a muted AVPlayer on the same URL; off for web streams so they aren't downloaded twice.
    var enablesPiP = true
    /// When set, media that can't be opened (VLC error, or nothing playing after `openTimeout`)
    /// closes the player quietly and calls this instead of showing the error alert.
    /// The browser uses it to fall back to the page's own player.
    var onPlaybackFailed: (() -> Void)?
    /// Seconds to wait for the first frame before `onPlaybackFailed` fires.
    var openTimeout: TimeInterval = 15
    /// Fired once the player has been dismissed (any reason).
    var onPlayerClosed: (() -> Void)?

    // MARK: - Resume / session hooks (used by JellyfinPlaybackSession)

    /// Stable key for the local resume position. Defaults to the URL, which breaks for
    /// streams whose URL carries a login token — set e.g. "jf_<itemId>".
    var resumeIdentifier: String?
    /// Server-side resume point (ms). Preferred over the local one when set before playback starts.
    var startAtMs: Int64?
    /// Real position on every auto-save tick (10 s), pause, seek end, background and close.
    var onPlaybackTime: ((_ positionMs: Int64, _ durationMs: Int64, _ isPaused: Bool) -> Void)?
    /// Fired once when the player closes: final position, and whether it played to the end.
    var onPlaybackSessionEnded: ((_ positionMs: Int64, _ durationMs: Int64, _ finished: Bool) -> Void)?
    /// Kept alive for the player's lifetime (e.g. a Jellyfin playback session).
    var playbackOwner: AnyObject?
    /// Re-open network streams after a drop, stall or premature end, at the last position.
    var autoReconnect = true
    private var hasStartedPlaying = false
    private var openTimeoutTimer: Timer?

    init(url: URL, subtitleURL: URL? = nil) {
        self.mediaURL    = url
        self.subtitleURL = subtitleURL
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - VLC
     let mediaPlayer = VLCMediaPlayer()

    // MARK: - PiP
    private var pipController: AVPictureInPictureController?
    /// Silent AVPlayer whose layer acts as the PiP content source.
    /// VLC doesn't expose an AVPlayerLayer, so we drive a muted parallel AVPlayer
    /// at the same URL purely to satisfy AVPictureInPictureController's requirements.
    private var pipAVPlayer:    AVPlayer?
    private var pipPlayerLayer: AVPlayerLayer?

    // MARK: - UI — surfaces
    private let videoView    = UIView()
    private var topGradView: UIView?
    private var botGradView: UIView?

    // Glass panels
    private let topPanel = UIVisualEffectView(effect: nil)
    private let botPanel = UIVisualEffectView(effect: nil)

    // MARK: - UI — top bar
    private let titleLabel     = UILabel()
    private let eyebrowLabel   = UILabel()   // "NOW PLAYING"
    private let episodeLabel   = UILabel()   // "S1 · E13" / year
    private let centerControls = UIStackView()
    private let closeButton    = UIButton(type: .system)
    private let airplayBtn     = UIButton(type: .system)
    private let pipButton      = UIButton(type: .system)

    // MARK: - UI — centre
    private let skipBackButton = UIButton(type: .system)
    private let playButton     = UIButton(type: .system)
    private let skipFwdButton  = UIButton(type: .system)
    private let playGlass      = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))

    // MARK: - UI — bottom bar
    private let seekBar      = SeekSlider()
    private let nextCapsule  = PlayerNextCapsule()
    private var optionsCard: PlayerOptionsCardView?
    // TMDB backdrop (shared with the stream player via TMDBArtwork)
    private let backdropIV   = UIImageView()
    private var backdropTask: Task<Void, Never>?
    private var backdropHasImage = false
    private var backdropWanted   = true   // true while loading / paused
    private let timeLabel    = UILabel()
    private let remainLabel  = UILabel()
    private let lockButton   = UIButton(type: .system)
    private let speedButton  = UIButton(type: .system)
    private let subtitleBtn  = UIButton(type: .system)
    private let aspectBtn    = UIButton(type: .system)
    private let sleepBtn     = UIButton(type: .system)
    private let settingsBtn  = UIButton(type: .system)
    // Seek tooltip
    private let seekTooltip  = UILabel()

    // MARK: - Volume / Brightness HUD
    // Brightness pill — anchored to the LEFT edge
    private let brightnessHudView  = UIView()
    private let brightnessHudIcon  = UIImageView()
    private let brightnessHudLabel = UILabel()
    // Volume pill — anchored to the RIGHT edge
    private let volumeHudView      = UIView()
    private let volumeHudIcon      = UIImageView()
    private let volumeHudLabel     = UILabel()
    private var hudHideTimer: Timer?

    // MARK: - Full-screen dim scrim (YouTube-style overlay shown with controls)
    private let dimOverlay = UIView()

    // MARK: - CADisplayLink for smooth seek updates
    private var displayLink: CADisplayLink?

    // MARK: - State
    private var controlsVisible   = true
    private var hideTimer:   Timer?
    private var sleepTimer:  Timer?
    private var isLocked     = false
    private var isSeeking    = false

    private var playbackSpeeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    private var speedIndex = 2

    private var aspectRatios = AspectRatio.allCases
    private var aspectIndex  = 0

    private var resumeKey: String { "vlc_pos_\(resumeIdentifier ?? mediaURL.absoluteString)" }
    private var subtitleKey: String { "vlc_srt_\(mediaURL.absoluteString)" }

    // Global subtitle style preference keys (shared across all media)
    private enum SubtitlePrefKeys {
        static let fontSize         = "vlcSubFontSize"
        static let bgOpacity        = "vlcSubBgOpacity"
        static let fontColor        = "vlcSubFontColor"
        static let positionX        = "vlcSubPositionX"   // normalised 0=left … 1=right
        static let positionY        = "vlcSubPositionY"   // normalised 0=top  … 1=bottom
        static let delayMicros      = "vlcSubDelayMicros"
        /// When true the drag-handle pill is permanently hidden even while controls are visible.
        static let dragHandleHidden = "vlcSubDragHandleHidden"
    }

    /// Persisted preference: when true the subtitle drag-handle is never shown,
    /// even if controls are visible and a subtitle is loaded.
    private var isDragHandleHidden: Bool =
        UserDefaults.standard.bool(forKey: SubtitlePrefKeys.dragHandleHidden)

    // Resume-position state machine
    /// Position loaded from UserDefaults at launch; consumed on first .playing event.
    private var pendingResumePosition: Float = 0
    /// Prevents the resume prompt from re-appearing after the user has already chosen.
    private var hasAttemptedResume: Bool = false
    /// Repeating timer that persists the playhead every 10 s so crashes don't lose progress.
    private var autoSaveTimer: Timer?

    // MARK: - Timeline clock / reconnect state
    private let clock = PlaybackClock()
    /// Last position known to be real (playing, or an explicit seek). Survives stream drops.
    private var lastGoodMs: Int64 = 0
    private var lastVLCMsSeen: Int32 = -1
    private var lastVLCProgressAt: CFTimeInterval = 0
    private var lastScrubSeekAt: CFTimeInterval = 0
    private var playedToEnd = false
    private var sessionEndReported = false
    private var isReconnecting = false
    private var reconnectAttempt = 0
    private let maxReconnectAttempts = 6
    private var reconnectTimer: Timer?
    private var watchdogTimer: Timer?
    private var stableSince: CFTimeInterval = 0
    private var pathMonitor: NWPathMonitor?
    private var networkAvailable = true
    private let reconnectBanner = PlayerReconnectBanner()
    private var reconnectResumeMs: Int64 = 0
    private var lastReadBytes: Int32 = -1
    private var lastBytesAt: CFTimeInterval = 0
    private var lastAudioBuffers: Int32 = -1
    private var audioSilentSince: CFTimeInterval = 0
    private var audioRecoveries: [CFTimeInterval] = []
    private var knownDurationMs: Int64 = 0
    /// Set to true before any dismiss call so the VLC .stopped delegate event never triggers a second dismiss.
     var isDismissing: Bool = false

    /// Counts `mediaPlayer.stop()` calls made by `switchToURL()` that are
    /// still awaiting their async `.stopped` delegate callback. VLC's
    /// `.stopped` notification is dispatched async, so switching episodes
    /// quickly can have two stops in flight at once — a plain Bool here
    /// let the first `.stopped` "consume" the flag and left the second one
    /// mistaking a normal swap-induced stop for a real playback stop,
    /// which incorrectly closed the player.
    var pendingSwitchStops: Int = 0

    /// True while the error alert is on screen.
    private var isShowingErrorAlert: Bool = false
    /// When true, scheduleHideControls() is a no-op so controls stay pinned.
     var controlsPinned: Bool = false

    // MARK: - Subtitle Settings State
    private var subtitleFontSize:    Int     = {
        let v = UserDefaults.standard.integer(forKey: SubtitlePrefKeys.fontSize)
        return v == 0 ? 100 : v
    }()
    private var subtitleBgOpacity:   Int     = UserDefaults.standard.integer(forKey: SubtitlePrefKeys.bgOpacity)
    private var subtitleDelayMicros: Int     = UserDefaults.standard.integer(forKey: SubtitlePrefKeys.delayMicros)
    private var subtitleFontColor:   Int     = {
        let v = UserDefaults.standard.integer(forKey: SubtitlePrefKeys.fontColor)
        return v == 0 ? 0xFFFFFF : v
    }()

    /// Normalised X position: 0.0 = left edge, 0.5 = centre, 1.0 = right edge.
    private var subtitlePositionX: CGFloat = {
        let d = UserDefaults.standard
        return d.object(forKey: SubtitlePrefKeys.positionX) != nil
            ? CGFloat(d.double(forKey: SubtitlePrefKeys.positionX))
            : 0.5
    }()
    /// Normalised Y position: 0.0 = top of usable area, 1.0 = bottom.
    private var subtitlePositionY: CGFloat = {
        let d = UserDefaults.standard
        return d.object(forKey: SubtitlePrefKeys.positionY) != nil
            ? CGFloat(d.double(forKey: SubtitlePrefKeys.positionY))
            : 1.0
    }()

    /// Active X + Y position constraints for the subtitle overlay (deactivated/replaced on change).
    private var subtitlePositionConstraints: [NSLayoutConstraint] = []

    // Drag-handle state: fractions captured at the moment the user touches down.
    private var dragStartPositionX: CGFloat = 0.5
    private var dragStartPositionY: CGFloat = 1.0

    // Vertical pan tracking
    private var swipeStartBrightness: CGFloat = 0
    private var swipeStartVolume:     Float   = 0

    // Horizontal pan seek tracking
    private var hPanStartPositionMs: Int32 = 0
    private var hPanLastShownSeconds: Int  = 0
    private let hPanSecsPerPoint: Double   = 0.3
    private weak var hPanRecognizer: UIPanGestureRecognizer?

    // Seek-pan overlay UI
    private let seekPanOverlay       = UIView()
    private let seekPanTimeLabel     = UILabel()
    private let seekPanDotLabel      = UILabel()
    private let seekPanDeltaLabel    = UILabel()
    private let seekPanProgressTrack = UIView()
    private let seekPanProgressFill  = UIView()
    private var seekPanProgressConstraint: NSLayoutConstraint?

    // MARK: - Subtitle Engine (custom renderer — VLC used for video only)
    private let subtitleEngine   = SubtitleEngine()
    private let subtitleOverlay  = SubtitleOverlayView()

    /// Internal subtitle tracks embedded in the video file.
    /// Populated once VLC reaches the `.playing` state (tracks aren't available before then).
    /// Each element is `(name: String, index: Int32)` where index is passed to
    /// `mediaPlayer.currentVideoSubTitleIndex`. Index -1 means "disabled".
    private var internalSubtitleTracks: [(name: String, index: Int32)] = []
    /// The VLC track index currently active, or -1 when using the external SubtitleEngine.
    private var activeInternalTrackIndex: Int32 = -1
    /// Small 4-arrow pill that floats above the subtitle; draggable in 2D when controls are up.
    private let subtitleDragHandle = SubtitleDragHandleView()

    // Haptic engines
    private let impactLight  = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        impactLight.prepare()
        impactMedium.prepare()
        setupVideoView()
        setupGradients()
        setupCentreControls()
        setupTopPanel()
        setupBottomPanel()
        setupHUD()
        setupSwipeSeekOverlay()
        setupSubtitleOverlay()
        setupGestures()
        setupPiP()
        startPlayback()
        loadBackdrop()
        registerAppLifecycleObservers()
        startReconnectSupport()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Only tear down when the player itself is leaving the screen.
        // viewDidDisappear also fires when a sheet the player *presents*
        // (subtitle menu, settings, sleep timer) is dismissed — in that case
        // isBeingDismissed and isMovingFromParent are both false, so we bail
        // out early and leave VLC running.
        guard isBeingDismissed || isMovingFromParent else { return }
        openTimeoutTimer?.invalidate(); openTimeoutTimer = nil
        removeAppLifecycleObservers()
        displayLink?.invalidate()
        stopAutoSaveTimer()
        savePosition()
        isDismissing = true          // must be set BEFORE mediaPlayer.stop()
        mediaPlayer.stop()           // VLC enqueues .stopped async; isDismissing
                                     // is already true when the delegate reads it
        hideTimer?.invalidate()
        sleepTimer?.invalidate()
        stopReconnectSupport()
        reportSessionEnd()
        onPlayerClosed?(); onPlayerClosed = nil
    }

    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    private var lastLayoutBounds: CGRect = .zero

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let g = topGradView?.layer.sublayers?.first as? CAGradientLayer {
            g.frame = topGradView!.bounds
        }
        if let g = botGradView?.layer.sublayers?.first as? CAGradientLayer {
            g.frame = botGradView!.bounds
        }
        playGlass.layer.cornerRadius = 0
        topPanel.layer.cornerRadius  = 0
        botPanel.layer.cornerRadius  = 0

        if view.bounds != lastLayoutBounds {
            lastLayoutBounds = view.bounds
            updateSubtitlePositionConstraint(animated: false)
        }
    }

    // MARK: - Video surface
    private func setupVideoView() {
        videoView.backgroundColor = .black
        videoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoView)
        pin(videoView, to: view)

        dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        dimOverlay.alpha = 1
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimOverlay)
        pin(dimOverlay, to: view)

        // Clear TMDB backdrop: shown while the file opens and whenever paused.
        backdropIV.contentMode = .scaleAspectFill
        backdropIV.clipsToBounds = true
        backdropIV.backgroundColor = .black
        backdropIV.alpha = 0
        backdropIV.isUserInteractionEnabled = false
        backdropIV.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(backdropIV, aboveSubview: dimOverlay)
        pin(backdropIV, to: view)
    }

    // MARK: - TMDB backdrop
    private func loadBackdrop() {
        backdropTask?.cancel()
        backdropIV.image = nil; backdropHasImage = false; backdropIV.alpha = 0
        backdropWanted = true
        let file = mediaURL
        backdropTask = Task { @MainActor [weak self] in
            guard let url = await TMDBArtwork.backdropURL(forFile: file),
                  let img = await TMDBArtwork.image(at: url),
                  !Task.isCancelled, let self, self.mediaURL == file else { return }
            self.backdropIV.image = img
            self.backdropHasImage = true
            self.setBackdrop(visible: self.backdropWanted)
        }
    }

    private func setBackdrop(visible: Bool) {
        backdropWanted = visible
        let target: CGFloat = (visible && backdropHasImage) ? 1 : 0
        UIView.animate(withDuration: 0.35, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.backdropIV.alpha = target
        }
    }

    // MARK: - Gradients (soft vignette)
    private func setupGradients() {
        let top = makeGradientView(top: true)
        let bot = makeGradientView(top: false)
        topGradView = top
        botGradView = bot
        view.addSubview(top)
        view.addSubview(bot)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 140),
            bot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bot.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bot.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bot.heightAnchor.constraint(equalToConstant: 220),
        ])
    }

    // MARK: - Top panel (glass)
    private func setupTopPanel() {
        topPanel.clipsToBounds = true
        topPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topPanel)

        NSLayoutConstraint.activate([
            topPanel.topAnchor.constraint(equalTo: view.topAnchor),
            topPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topPanel.heightAnchor.constraint(equalToConstant: 100),
        ])

        styleIconButton(closeButton, icon: "xmark", size: 16, padding: 28)   // 44 × 44 glass circle
        closeButton.tintColor = .white
        PlayerTheme.backWithGlass(closeButton, cornerRadius: 22)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        // Stream-player header: NOW PLAYING / big title / episode line.
        let kern: [NSAttributedString.Key: Any] = [.kern: 1.2, .foregroundColor: UIColor.white.withAlphaComponent(0.72),
                                                   .font: UIFont.systemFont(ofSize: 11, weight: .semibold)]
        eyebrowLabel.attributedText = NSAttributedString(string: "NOW PLAYING", attributes: kern)
        titleLabel.font          = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor     = .white
        titleLabel.textAlignment = .natural
        titleLabel.lineBreakMode = .byTruncatingTail
        episodeLabel.font        = .systemFont(ofSize: 14, weight: .regular)
        episodeLabel.textColor   = UIColor.white.withAlphaComponent(0.6)
        episodeLabel.lineBreakMode = .byTruncatingTail
        updateTitleLabels()

        styleIconButton(airplayBtn, icon: "airplayvideo", size: 17, padding: 27)
        // AVRoutePickerView is the only reliable way to trigger the AirPlay picker.
        // We overlay it (transparent, user-interaction enabled) on top of airplayBtn
        // so our button still provides the visible icon/tint while the picker handles touches.
        let routePicker = AVRoutePickerView()
        routePicker.tintColor                    = .clear        // hide default styling
        routePicker.activeTintColor              = .clear
        routePicker.backgroundColor              = .clear
        routePicker.isUserInteractionEnabled     = true
        routePicker.translatesAutoresizingMaskIntoConstraints = false
        airplayBtn.addSubview(routePicker)
        NSLayoutConstraint.activate([
            routePicker.topAnchor.constraint(equalTo: airplayBtn.topAnchor),
            routePicker.leadingAnchor.constraint(equalTo: airplayBtn.leadingAnchor),
            routePicker.trailingAnchor.constraint(equalTo: airplayBtn.trailingAnchor),
            routePicker.bottomAnchor.constraint(equalTo: airplayBtn.bottomAnchor),
        ])
        styleIconButton(pipButton, icon: "ellipsis.vertical", size: 17)

        // Sleep timer & settings now live up here (moved off the bottom bar to
        // free up space there); grouped tightly so the top row stays one line.
        PlayerTheme.styleChip(sleepBtn, symbol: "moon.zzz", title: nil)
        sleepBtn.addTarget(self, action: #selector(showSleepTimer), for: .touchUpInside)

        styleIconButton(settingsBtn, icon: "slider.horizontal.3", size: 17, padding: 27)
        settingsBtn.addTarget(self, action: #selector(optionsTapped), for: .touchUpInside)

        // Lock, subtitles and aspect moved up here from the old bottom row.
        styleIconButton(lockButton, icon: "lock.open", size: 16, padding: 28)   // 44 × 44 glass circle
        PlayerTheme.backWithGlass(lockButton, cornerRadius: 22)
        lockButton.addTarget(self, action: #selector(toggleLock), for: .touchUpInside)
        styleIconButton(subtitleBtn, icon: "captions.bubble", size: 17, padding: 27)
        subtitleBtn.addTarget(self, action: #selector(subtitleBtnTapped), for: .touchUpInside)
        PlayerTheme.styleChip(aspectBtn, symbol: "aspectratio", title: "Fit")
        aspectBtn.addTarget(self, action: #selector(cycleAspect), for: .touchUpInside)
        [airplayBtn, lockButton, subtitleBtn, settingsBtn].forEach { $0.tintColor = .white }

        // Right side: one black-glass pill. Speed / aspect / sleep live as chips in the
        // bottom row; lock floats on the left edge.
        let iconCluster = UIStackView(arrangedSubviews: [airplayBtn, subtitleBtn, settingsBtn])
        iconCluster.axis      = .horizontal
        iconCluster.alignment = .center
        iconCluster.spacing   = 0
        iconCluster.isLayoutMarginsRelativeArrangement = true
        iconCluster.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        PlayerTheme.backWithGlass(iconCluster, cornerRadius: 22)

        let titleStack = UIStackView(arrangedSubviews: [eyebrowLabel, titleLabel, episodeLabel])
        titleStack.axis = .vertical; titleStack.spacing = 2; titleStack.alignment = .leading
        titleStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iconCluster.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [closeButton, titleStack, UIView(), iconCluster])
        row.axis      = .horizontal
        row.alignment = .center
        row.spacing   = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        topPanel.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: topPanel.contentView.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: topPanel.contentView.trailingAnchor, constant: -12),
            row.bottomAnchor.constraint(equalTo: topPanel.contentView.bottomAnchor, constant: -6),
            row.heightAnchor.constraint(equalToConstant: 64),
        ])

        view.addSubview(lockButton)
        NSLayoutConstraint.activate([
            lockButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            lockButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    /// Splits the filename into a clean title + "S1 · E13" / year line (stream-player header).
    private func updateTitleLabels() {
        if let override = titleOverride, !override.isEmpty {
            titleLabel.text = override
            episodeLabel.text = mediaURL.host
            episodeLabel.isHidden = (episodeLabel.text == nil)
            return
        }
        let p = SubtitleBestMatchQueryBuilder.parse(mediaURL)
        titleLabel.text = p.title.isEmpty ? mediaURL.deletingPathExtension().lastPathComponent : p.title
        if let sn = p.season, let ep = p.episode { episodeLabel.text = "S\(sn) · E\(ep)" }
        else if let y = p.year { episodeLabel.text = String(y) }
        else { episodeLabel.text = nil }
        episodeLabel.isHidden = (episodeLabel.text == nil)
    }

    @objc private func optionsTapped() { impactLight.impactOccurred(); presentOptionsCard(tab: 0) }

    // MARK: - Transport controls (now merged directly into the bottom bar's single line)
    private func setupCentreControls() {
        // Big gradient play/pause in the middle with ±10 s on either side (stream-player layout).
        styleIconButton(skipBackButton, icon: "gobackward.10", size: 26, padding: 32)   // 58 × 58
        skipBackButton.tintColor = .white
        PlayerTheme.backWithGlass(skipBackButton, cornerRadius: 29)
        skipBackButton.addTarget(self, action: #selector(skipBack), for: .touchUpInside)

        styleIconButton(playButton, icon: "pause.fill", size: 30, padding: 54)   // 84 × 84
        playButton.tintColor = .white
        playButton.backgroundColor = .clear
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)

        styleIconButton(skipFwdButton, icon: "goforward.10", size: 26, padding: 32)
        skipFwdButton.tintColor = .white
        PlayerTheme.backWithGlass(skipFwdButton, cornerRadius: 29)
        skipFwdButton.addTarget(self, action: #selector(skipForward), for: .touchUpInside)

        // Black disc sits BEHIND the button (a sublayer on the button covered its icon).
        let playDisc = UIView()
        playDisc.isUserInteractionEnabled = false
        playDisc.backgroundColor = PlayerTheme.surface.withAlphaComponent(0.85)
        playDisc.layer.borderWidth = 1
        playDisc.layer.borderColor = PlayerTheme.edge.cgColor
        playDisc.layer.cornerRadius = 42
        playDisc.clipsToBounds = true
        let playHolder = UIView()
        playHolder.translatesAutoresizingMaskIntoConstraints = false
        playDisc.translatesAutoresizingMaskIntoConstraints = false
        playHolder.addSubview(playDisc)
        playHolder.addSubview(playButton)
        NSLayoutConstraint.activate([
            playHolder.widthAnchor.constraint(equalToConstant: 84),
            playHolder.heightAnchor.constraint(equalToConstant: 84),
            playDisc.topAnchor.constraint(equalTo: playHolder.topAnchor),
            playDisc.bottomAnchor.constraint(equalTo: playHolder.bottomAnchor),
            playDisc.leadingAnchor.constraint(equalTo: playHolder.leadingAnchor),
            playDisc.trailingAnchor.constraint(equalTo: playHolder.trailingAnchor),
            playButton.centerXAnchor.constraint(equalTo: playHolder.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: playHolder.centerYAnchor),
        ])
        for b in [skipBackButton, skipFwdButton, playHolder] { applyButtonShadow(b) }

        centerControls.axis = .horizontal
        centerControls.alignment = .center
        centerControls.spacing = 44
        centerControls.addArrangedSubview(skipBackButton)
        centerControls.addArrangedSubview(playHolder)
        centerControls.addArrangedSubview(skipFwdButton)
        centerControls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(centerControls)
        NSLayoutConstraint.activate([
            centerControls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            centerControls.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func applyButtonShadow(_ btn: UIView) {
        btn.layer.shadowColor   = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.6
        btn.layer.shadowRadius  = 4
        btn.layer.shadowOffset  = CGSize(width: 0, height: 1)
    }

    // MARK: - Bottom panel (glass)
    private func setupBottomPanel() {
        botPanel.clipsToBounds = true
        botPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(botPanel)

        NSLayoutConstraint.activate([
            botPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            botPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            botPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        for lbl in [timeLabel, remainLabel] {
            lbl.font      = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            lbl.textColor = .white
            lbl.widthAnchor.constraint(equalToConstant: 60).isActive = true
        }
        remainLabel.textColor     = UIColor.white.withAlphaComponent(0.78)
        remainLabel.textAlignment = .right
        timeLabel.text   = "0:00"
        remainLabel.text = "0:00"

        seekBar.minimumValue = 0; seekBar.maximumValue = 1; seekBar.value = 0
        PlayerTheme.style(seekBar, scrubbing: false)
        seekBar.addTarget(self, action: #selector(seekBegan),   for: .touchDown)
        seekBar.addTarget(self, action: #selector(seekChanged), for: .valueChanged)
        seekBar.addTarget(self, action: #selector(seekEnded),   for: [.touchUpInside, .touchUpOutside])
        seekBar.translatesAutoresizingMaskIntoConstraints = false
        seekBar.heightAnchor.constraint(equalToConstant: 24).isActive = true

        seekTooltip.font            = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        seekTooltip.textColor       = .white
        seekTooltip.textAlignment   = .center
        seekTooltip.backgroundColor = PlayerTheme.surface.withAlphaComponent(0.9)
        seekTooltip.layer.borderWidth = 1
        seekTooltip.layer.borderColor = PlayerTheme.edge.cgColor
        seekTooltip.layer.cornerRadius = 8
        seekTooltip.clipsToBounds      = true
        seekTooltip.alpha              = 0
        // TAMIC must be true here: the tooltip is positioned via .frame/.center in seekChanged.
        // With TAMIC=false and only width/height constraints the solver leaves position at (0,0)
        // and overrides any manual .center assignment on the next layout pass.
        seekTooltip.translatesAutoresizingMaskIntoConstraints = true
        seekTooltip.bounds = CGRect(origin: .zero, size: CGSize(width: 64, height: 24))
        view.addSubview(seekTooltip)

        // sleepBtn / settingsBtn are now configured in setupTopPanel() and live in the top bar.

        PlayerTheme.styleChip(speedButton, symbol: "speedometer", title: "1×")
        speedButton.addTarget(self, action: #selector(cycleSpeed), for: .touchUpInside)

        nextCapsule.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        nextCapsule.configure(title: nil)

        // Row 1: time · seek bar · remaining.  Row 2: chips on the left, Next on the right.
        let seekRow = UIStackView(arrangedSubviews: [timeLabel, seekBar, remainLabel])
        seekRow.axis = .horizontal; seekRow.alignment = .center; seekRow.spacing = 12

        let chipRow = UIStackView(arrangedSubviews: [speedButton, aspectBtn, sleepBtn, UIView(), nextCapsule])
        chipRow.axis = .horizontal; chipRow.alignment = .center; chipRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [seekRow, chipRow])
        stack.axis = .vertical; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        botPanel.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: botPanel.contentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: botPanel.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: botPanel.contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    // MARK: - Seek-pan overlay
    private func setupSwipeSeekOverlay() {
        seekPanOverlay.backgroundColor  = .clear   // no pill background
        seekPanOverlay.layer.cornerRadius = 22
        seekPanOverlay.layer.cornerCurve  = .continuous
        seekPanOverlay.clipsToBounds      = true
        seekPanOverlay.alpha              = 0
        seekPanOverlay.transform          = CGAffineTransform(scaleX: 0.88, y: 0.88)
        seekPanOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(seekPanOverlay)

        seekPanTimeLabel.font          = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        seekPanTimeLabel.textColor     = .white
        seekPanTimeLabel.textAlignment = .right
        seekPanTimeLabel.setContentHuggingPriority(.required, for: .horizontal)
        seekPanTimeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        seekPanTimeLabel.translatesAutoresizingMaskIntoConstraints = false

        seekPanDotLabel.text           = "·"
        seekPanDotLabel.font           = .systemFont(ofSize: 14, weight: .light)
        seekPanDotLabel.textColor      = UIColor.white.withAlphaComponent(0.45)
        seekPanDotLabel.textAlignment  = .center
        seekPanDotLabel.setContentHuggingPriority(.required, for: .horizontal)
        seekPanDotLabel.translatesAutoresizingMaskIntoConstraints = false

        seekPanDeltaLabel.font          = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        seekPanDeltaLabel.textColor     = .white
        seekPanDeltaLabel.textAlignment = .left
        seekPanDeltaLabel.setContentHuggingPriority(.required, for: .horizontal)
        seekPanDeltaLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        seekPanDeltaLabel.translatesAutoresizingMaskIntoConstraints = false

        for l in [seekPanTimeLabel, seekPanDotLabel, seekPanDeltaLabel] {
            l.layer.shadowColor = UIColor.black.cgColor; l.layer.shadowOpacity = 0.9
            l.layer.shadowRadius = 3; l.layer.shadowOffset = CGSize(width: 0, height: 1)
            l.layer.masksToBounds = false
        }
        seekPanProgressTrack.backgroundColor    = UIColor.white.withAlphaComponent(0.35)
        seekPanProgressTrack.layer.cornerRadius = 1
        seekPanProgressTrack.clipsToBounds      = true
        seekPanProgressTrack.translatesAutoresizingMaskIntoConstraints = false

        seekPanProgressFill.backgroundColor    = .clear
        seekPanProgressFill.layer.cornerRadius = 1
        seekPanProgressFill.clipsToBounds      = true
        let fillGrad = PlayerGradientView(colors: [PlayerTheme.accent, PlayerTheme.accentB])
        fillGrad.translatesAutoresizingMaskIntoConstraints = false
        seekPanProgressFill.addSubview(fillGrad)
        NSLayoutConstraint.activate([
            fillGrad.topAnchor.constraint(equalTo: seekPanProgressFill.topAnchor),
            fillGrad.bottomAnchor.constraint(equalTo: seekPanProgressFill.bottomAnchor),
            fillGrad.leadingAnchor.constraint(equalTo: seekPanProgressFill.leadingAnchor),
            fillGrad.trailingAnchor.constraint(equalTo: seekPanProgressFill.trailingAnchor),
        ])
        seekPanProgressFill.translatesAutoresizingMaskIntoConstraints = false
        seekPanProgressTrack.addSubview(seekPanProgressFill)

        let labelsStack = UIStackView(arrangedSubviews: [seekPanTimeLabel, seekPanDotLabel, seekPanDeltaLabel])
        labelsStack.axis      = .horizontal
        labelsStack.alignment = .center
        labelsStack.spacing   = 6
        labelsStack.translatesAutoresizingMaskIntoConstraints = false

        seekPanOverlay.addSubview(labelsStack)
        seekPanOverlay.addSubview(seekPanProgressTrack)

        let fillWidth = seekPanProgressFill.widthAnchor.constraint(equalToConstant: 0)
        seekPanProgressConstraint = fillWidth

        NSLayoutConstraint.activate([
            seekPanOverlay.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            seekPanOverlay.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -104),
            seekPanOverlay.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            seekPanOverlay.heightAnchor.constraint(equalToConstant: 44),

            labelsStack.centerXAnchor.constraint(equalTo: seekPanOverlay.centerXAnchor),
            labelsStack.centerYAnchor.constraint(equalTo: seekPanOverlay.centerYAnchor, constant: -4),
            labelsStack.leadingAnchor.constraint(greaterThanOrEqualTo: seekPanOverlay.leadingAnchor, constant: 18),
            labelsStack.trailingAnchor.constraint(lessThanOrEqualTo: seekPanOverlay.trailingAnchor, constant: -18),

            seekPanProgressTrack.leadingAnchor.constraint(equalTo: seekPanOverlay.leadingAnchor, constant: 14),
            seekPanProgressTrack.trailingAnchor.constraint(equalTo: seekPanOverlay.trailingAnchor, constant: -14),
            seekPanProgressTrack.bottomAnchor.constraint(equalTo: seekPanOverlay.bottomAnchor, constant: -7),
            seekPanProgressTrack.heightAnchor.constraint(equalToConstant: 2),

            seekPanProgressFill.leadingAnchor.constraint(equalTo: seekPanProgressTrack.leadingAnchor),
            seekPanProgressFill.topAnchor.constraint(equalTo: seekPanProgressTrack.topAnchor),
            seekPanProgressFill.bottomAnchor.constraint(equalTo: seekPanProgressTrack.bottomAnchor),
            fillWidth,
        ])
    }

    private func showSeekPanOverlay() {
        seekPanOverlay.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.28, delay: 0,
                       usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.seekPanOverlay.alpha     = 1
            self.seekPanOverlay.transform = .identity
        }
    }

    private func hideSeekPanOverlay() {
        UIView.animate(withDuration: 0.18, delay: 0.05,
                       options: [.beginFromCurrentState, .curveEaseIn]) {
            self.seekPanOverlay.alpha     = 0
            self.seekPanOverlay.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
        }
    }

    // MARK: - HUD
    private func setupHUD() {
        // Helper that wires up a compact black pill with icon + % label
        func buildPill(hud: UIView, icon: UIImageView, label: UILabel) {
            hud.backgroundColor    = UIColor.black.withAlphaComponent(0.82)
            hud.clipsToBounds      = true
            hud.layer.cornerRadius = 11
            hud.alpha              = 0
            hud.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hud)

            icon.tintColor   = .white
            icon.contentMode = .scaleAspectFit
            icon.translatesAutoresizingMaskIntoConstraints = false

            label.font          = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor     = .white
            label.textAlignment = .left
            label.translatesAutoresizingMaskIntoConstraints = false

            hud.addSubview(icon)
            hud.addSubview(label)

            NSLayoutConstraint.activate([
                hud.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -40),
                hud.widthAnchor.constraint(equalToConstant: 80),
                hud.heightAnchor.constraint(equalToConstant: 36),

                icon.leadingAnchor.constraint(equalTo: hud.leadingAnchor, constant: 9),
                icon.centerYAnchor.constraint(equalTo: hud.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),

                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: hud.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: hud.centerYAnchor),
            ])
        }

        buildPill(hud: brightnessHudView, icon: brightnessHudIcon, label: brightnessHudLabel)
        buildPill(hud: volumeHudView,     icon: volumeHudIcon,     label: volumeHudLabel)

        // Brightness on the LEFT
        brightnessHudView.leadingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20).isActive = true

        // Volume on the RIGHT
        volumeHudView.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20).isActive = true
    }

    private func showBrightnessHUD(icon: String, value: Float) {
        brightnessHudIcon.image = UIImage(systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        brightnessHudLabel.text = "\(Int((value * 100).rounded()))%"
        hudHideTimer?.invalidate()
        UIView.animate(withDuration: 0.12) { self.brightnessHudView.alpha = 1 }
        hudHideTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            UIView.animate(withDuration: 0.3) {
                self?.brightnessHudView.alpha = 0
            }
        }
    }

    private func showVolumeHUD(icon: String, value: Float) {
        volumeHudIcon.image = UIImage(systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        volumeHudLabel.text = "\(Int((value * 100).rounded()))%"
        hudHideTimer?.invalidate()
        UIView.animate(withDuration: 0.12) { self.volumeHudView.alpha = 1 }
        hudHideTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            UIView.animate(withDuration: 0.3) {
                self?.volumeHudView.alpha = 0
            }
        }
    }

    // MARK: - Controls overlay
    private var allPanels: [UIView] {
        [dimOverlay, topPanel, centerControls, botPanel, topGradView, botGradView, lockButton].compactMap { $0 }
    }

     func showControls() {
        guard !controlsVisible else { scheduleHideControls(); return }
        controlsVisible = true
        allPanels.forEach { $0.layer.removeAllAnimations() }
        subtitleDragHandle.layer.removeAllAnimations()
        // Keep drag handle above everything (spinners, overlays) that may have been
        // inserted on top of it since the last show.
        view.bringSubviewToFront(subtitleDragHandle)
        UIView.animate(withDuration: 0.22, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.allPanels.forEach { $0.alpha = 1; $0.transform = .identity }
            // Only show handle when a subtitle is loaded AND the user hasn't hidden it.
            if self.subtitleEngine.isLoaded && !self.isDragHandleHidden {
                self.subtitleDragHandle.alpha = 1
            }
        }
        scheduleHideControls()
    }

     func hideControls() {
        guard controlsVisible else { return }
        controlsVisible = false
        allPanels.forEach { $0.layer.removeAllAnimations() }
        subtitleDragHandle.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.28, delay: 0,
                       usingSpringWithDamping: 1.0, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.allPanels.forEach { $0.alpha = 0 }
            self.subtitleDragHandle.alpha = 0
        }
    }

    private func scheduleHideControls() {
        guard !controlsPinned else { return }
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
            guard let self, self.mediaPlayer.isPlaying, !self.isSeeking else { return }
            self.hideControls()
        }
    }

    // MARK: - PiP
    private func setupPiP() {
        guard enablesPiP, AVPictureInPictureController.isPictureInPictureSupported() else {
            pipButton.isHidden = true; return
        }
        // VLC does not expose an AVPlayerLayer, so back PiP with a muted AVPlayer
        // playing the same URL. VLC remains the visible renderer; this layer sits
        // behind it (frame = .zero) and is used solely as the content source.
        let player = AVPlayer(url: mediaURL)
        player.isMuted = true
        player.allowsExternalPlayback = false
        let layer = AVPlayerLayer(player: player)
        layer.frame = .zero
        videoView.layer.insertSublayer(layer, at: 0)
        pipAVPlayer    = player
        pipPlayerLayer = layer
        pipController  = AVPictureInPictureController(playerLayer: layer)
    }

    @objc private func settingsTapped() {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.overrideUserInterfaceStyle = .dark

        let optionsAction = UIAlertAction(title: "Options", style: .default) { [weak self] _ in
            self?.presentOptionsCard(tab: 2)
        }
        optionsAction.setValue(UIImage(systemName: "slider.horizontal.3"), forKey: "image")
        sheet.addAction(optionsAction)

        let openURLAction = UIAlertAction(title: "Open URL", style: .default) { [weak self] _ in
            self?.promptOpenURL()
        }
        openURLAction.setValue(UIImage(systemName: "link"), forKey: "image")
        sheet.addAction(openURLAction)

        if let pip = pipController {
            let pipAction = UIAlertAction(title: "Picture in Picture", style: .default) { _ in
                pip.startPictureInPicture()
            }
            pipAction.setValue(UIImage(systemName: "pip.enter"), forKey: "image")
            sheet.addAction(pipAction)
        }

        // Only offer handle toggle when a subtitle is actually loaded —
        // there is nothing to show/hide otherwise.
        if subtitleEngine.isLoaded {
            let isHidden     = isDragHandleHidden
            let handleTitle  = isHidden ? "Show Subtitle Handle" : "Hide Subtitle Handle"
            let handleIcon   = isHidden ? "arrow.up.and.down.and.arrow.left.and.right"
                                        : "eye.slash"
            let handleAction = UIAlertAction(title: handleTitle, style: .default) { [weak self] _ in
                self?.toggleDragHandleVisibility()
            }
            handleAction.setValue(UIImage(systemName: handleIcon), forKey: "image")
            sheet.addAction(handleAction)
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.view.tintColor = PlayerTheme.accent
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = settingsBtn; pop.sourceRect = settingsBtn.bounds
        }
        present(sheet, animated: true)
        showControls()
    }

    /// Flips `isDragHandleHidden`, persists the preference, and animates the pill
    /// in or out immediately if the controls happen to be on-screen right now.
    private func toggleDragHandleVisibility() {
        isDragHandleHidden = !isDragHandleHidden
        UserDefaults.standard.set(isDragHandleHidden, forKey: SubtitlePrefKeys.dragHandleHidden)

        guard subtitleEngine.isLoaded else { return }
        let targetAlpha: CGFloat = (!isDragHandleHidden && controlsVisible) ? 1 : 0
        subtitleDragHandle.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.22, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.subtitleDragHandle.alpha = targetAlpha
        }
    }

    private func promptOpenURL() {
        let alert = UIAlertController(title: "Open URL", message: "Enter a video or stream URL",
                                      preferredStyle: .alert)
        alert.overrideUserInterfaceStyle = .dark
        alert.addTextField { tf in
            tf.placeholder            = "https://example.com/video.mp4"
            tf.keyboardType           = .URL
            tf.autocorrectionType     = .no
            tf.autocapitalizationType = .none
            tf.clearButtonMode        = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Play", style: .default) { [weak self] _ in
            guard let self,
                  let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, let url = URL(string: raw) else { return }
            self.switchToURL(url)
        })
        present(alert, animated: true)
    }

    // MARK: - Subtitle overlay layout  ─────────────────────────────────────────

    private func setupSubtitleOverlay() {
        // ── Subtitle text overlay ──────────────────────────────────────────────
        subtitleOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(subtitleOverlay, belowSubview: botPanel)

        // Max width cap so long text wraps rather than overflows the screen.
        // A greaterThanOrEqual/lessThanOrEqual pair keeps the overlay on-screen
        // even when the centerX constraint tries to push it to an edge.
        // (These required-priority bounds win over the defaultHigh centerX below.)
        NSLayoutConstraint.activate([
            subtitleOverlay.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.88),
            subtitleOverlay.heightAnchor.constraint(lessThanOrEqualToConstant: 140),
            subtitleOverlay.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 8),
            subtitleOverlay.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
        ])

        // Apply initial 2D position (no animation at launch).
        applySubtitlePosition(x: subtitlePositionX, y: subtitlePositionY, animated: false)

        // Seed style from persisted settings.
        subtitleOverlay.fontSize     = subtitlePtSize(for: subtitleFontSize)
        subtitleOverlay.fontColorHex = subtitleFontColor
        subtitleOverlay.bgOpacity    = subtitleBgOpacity

        // ── Drag handle ────────────────────────────────────────────────────────
        // Floats above the subtitle overlay; shown/hidden with the control panels.
        subtitleDragHandle.translatesAutoresizingMaskIntoConstraints = false
        subtitleDragHandle.alpha = 0   // hidden until controls appear
        view.insertSubview(subtitleDragHandle, aboveSubview: subtitleOverlay)

        // Handle sits above the subtitle box, horizontally aligned to it.
        // The bottomAnchor on subtitleOverlay tracks its content size automatically.
        NSLayoutConstraint.activate([
            subtitleDragHandle.centerXAnchor.constraint(equalTo: subtitleOverlay.centerXAnchor),
            subtitleDragHandle.bottomAnchor.constraint(equalTo: subtitleOverlay.topAnchor, constant: -6),
        ])

        // Capture start fractions when the user first touches the handle.
        subtitleDragHandle.onDragBegan = { [weak self] in
            guard let self else { return }
            self.dragStartPositionX = self.subtitlePositionX
            self.dragStartPositionY = self.subtitlePositionY
            self.impactLight.impactOccurred()
        }

        // Live 2D repositioning while dragging.
        // The handle reports the cumulative translation from drag-start.
        subtitleDragHandle.onDrag = { [weak self] tx, ty in
            guard let self, self.view.bounds.width > 0, self.view.bounds.height > 0 else { return }

            // Map pixel deltas → fraction deltas using the same travel distances
            // as updateSubtitlePositionConstraint, so 1 px maps to the same
            // fraction step regardless of screen size.
            let safeTop    = self.view.safeAreaInsets.top
            let safeBottom = self.view.safeAreaInsets.bottom
            let travelX    = self.view.bounds.width  * 0.8
            let travelY    = max(1, self.view.bounds.height - safeTop - safeBottom - 96 - 52)

            let newX = max(0, min(1, self.dragStartPositionX + tx / travelX))
            let newY = max(0, min(1, self.dragStartPositionY + ty / travelY))

            guard newX != self.subtitlePositionX || newY != self.subtitlePositionY else { return }
            self.subtitlePositionX = newX
            self.subtitlePositionY = newY
            self.updateSubtitlePositionConstraint(animated: false)
        }

        // Persist after the user lifts their finger.
        subtitleDragHandle.onDragEnded = { [weak self] in
            guard let self else { return }
            let d = UserDefaults.standard
            d.set(Double(self.subtitlePositionX), forKey: SubtitlePrefKeys.positionX)
            d.set(Double(self.subtitlePositionY), forKey: SubtitlePrefKeys.positionY)
            self.scheduleHideControls()
        }
    }

    /// Moves the subtitle overlay to a normalised 2D position.
    /// - Parameters:
    ///   - x: 0.0 = left of the usable horizontal travel, 1.0 = right.
    ///   - y: 0.0 = top of the usable vertical area,     1.0 = bottom.
    private func applySubtitlePosition(x: CGFloat, y: CGFloat, animated: Bool = true) {
        subtitlePositionX = max(0, min(1, x))
        subtitlePositionY = max(0, min(1, y))
        updateSubtitlePositionConstraint(animated: animated)
    }

    /// Recomputes and re-activates the topAnchor + centerX constraints that drive
    /// the subtitle overlay's 2D position. Safe to call from both
    /// `applySubtitlePosition` and `viewDidLayoutSubviews`.
    private func updateSubtitlePositionConstraint(animated: Bool = false) {
        guard view.bounds.height > 0 else { return }

        NSLayoutConstraint.deactivate(subtitlePositionConstraints)
        subtitlePositionConstraints.removeAll()

        // Vertical travel — inset from safe area + control panels.
        let safeTop:    CGFloat = view.safeAreaInsets.top
        let safeBottom: CGFloat = view.safeAreaInsets.bottom
        let topMargin:  CGFloat = safeTop    + 96   // clears the top glass panel
        let botMargin:  CGFloat = safeBottom + 52   // clears the bottom glass panel
        let travelY:    CGFloat = max(0, view.bounds.height - topMargin - botMargin)

        // Horizontal travel — centred on screen, 80 % of width.
        let travelX: CGFloat = view.bounds.width * 0.8

        let topConstant = topMargin + subtitlePositionY * travelY
        let xOffset     = (subtitlePositionX - 0.5) * travelX

        // Y — required priority; always satisfied.
        let yC = subtitleOverlay.topAnchor.constraint(
            equalTo: view.topAnchor, constant: topConstant)

        // X — defaultHigh so the required leading/trailing bounds constraints
        // (installed in setupSubtitleOverlay) can clamp the overlay to the screen
        // without an unsatisfiable-constraint warning.
        let xC = subtitleOverlay.centerXAnchor.constraint(
            equalTo: view.centerXAnchor, constant: xOffset)
        xC.priority = .defaultHigh

        yC.isActive = true
        xC.isActive = true
        subtitlePositionConstraints = [yC, xC]

        if animated {
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.85, initialSpringVelocity: 0.2,
                           options: .beginFromCurrentState) {
                self.view.layoutIfNeeded()
            }
        } else {
            view.layoutIfNeeded()
        }
    }

    // Maps subtitle size percentage (75/100/150/200) → pt
    private func subtitlePtSize(for pct: Int) -> CGFloat {
        switch pct {
        case 75:  return 14
        case 150: return 26
        case 200: return 34
        default:  return 20   // 100 %
        }
    }

    // MARK: - Playback
    private func startPlayback() {
        clock.reset(); lastGoodMs = 0
        mediaPlayer.drawable = videoView
        mediaPlayer.delegate = self
        mediaPlayer.currentVideoSubTitleIndex = -1
        let media = VLCMedia(url: mediaURL)
        mediaOptions.forEach { media.addOption($0) }
        mediaPlayer.media = media
        mediaPlayer.play()

        // Browser hand-off: nothing on screen after `openTimeout` → the site refused us.
        if onPlaybackFailed != nil {
            openTimeoutTimer?.invalidate()
            openTimeoutTimer = Timer.scheduledTimer(withTimeInterval: openTimeout, repeats: false) { [weak self] _ in
                guard let self, !self.hasStartedPlaying else { return }
                self.failToCaller()
            }
        }

        if subtitleURL == nil,
           let savedPath = UserDefaults.standard.string(forKey: subtitleKey) {
            subtitleURL = URL(fileURLWithPath: savedPath)
        }
        loadSubtitleFile(subtitleURL)

        let saved = UserDefaults.standard.float(forKey: resumeKey)
        if saved > 0.01 && saved < 0.99 { pendingResumePosition = saved }
    }

    func switchToURL(_ url: URL) {
        savePosition(); stopAutoSaveTimer(); stopDisplayLink()

        // Reset next-episode overlay state for the incoming file. This path
        // can be hit outside of advanceToNextEpisode()'s own reset — without
        // this, a manual jump could inherit "already shown" (blocking the
        // overlay entirely) or the stale overlay view from whatever was on
        // screen a moment ago.
        // (The actual stale-time race is handled inside
        // tickNextEpisodeOverlay() via the elapsed-time + consistency guard.)
        nextEpisodeOverlayShown = false
        hideNextEpisodeOverlay()

        // Raise the flag BEFORE stop() so the .stopped delegate (which arrives
        // asynchronously via DispatchQueue.main.async) sees it still set.
        // Incremented (not just set true) so back-to-back switches each get
        // their own async .stopped consumed correctly — see the doc comment
        // on `pendingSwitchStops`.
        pendingSwitchStops += 1
        mediaURL              = url
        resumeIdentifier      = nil      // belonged to the previous item
        startAtMs             = nil
        clock.reset(); lastGoodMs = 0; playedToEnd = false; knownDurationMs = 0
        hasAttemptedResume    = false
        pendingResumePosition = 0
        subtitleURL           = nil
        internalSubtitleTracks    = []
        activeInternalTrackIndex  = -1
        subtitleEngine.clear()
        subtitleOverlay.setText(nil)
        updateTitleLabels()
        mediaPlayer.stop()          // .stopped delegate will consume one pendingSwitchStops
        loadBackdrop()
        let media = VLCMedia(url: url)
        mediaOptions.forEach { media.addOption($0) }
        mediaPlayer.media = media
        if let savedPath = UserDefaults.standard.string(forKey: subtitleKey) {
            subtitleURL = URL(fileURLWithPath: savedPath)
            loadSubtitleFile(subtitleURL)
        }
        let saved = UserDefaults.standard.float(forKey: resumeKey)
        if saved > 0.01 && saved < 0.99 { pendingResumePosition = saved }
        mediaPlayer.play()
        startDisplayLink(); startAutoSaveTimer(); showControls()
    }

    private func loadSubtitleFile(_ url: URL?) {
        if let url {
            subtitleURL = url
            subtitleEngine.load(url: url)
            UserDefaults.standard.set(url.path, forKey: subtitleKey)
            // Disable VLC's built-in renderer so it doesn't double-render
            // on top of our SubtitleOverlayView.
            mediaPlayer.currentVideoSubTitleIndex = -1
            activeInternalTrackIndex = -1
        } else {
            subtitleURL = nil
            subtitleEngine.clear()
            subtitleOverlay.setText(nil)
            UserDefaults.standard.removeObject(forKey: subtitleKey)
        }
    }

    /// Activates a VLC-internal subtitle track and disables the external SubtitleEngine.
    /// Pass -1 to disable all subtitles.
    private func selectInternalSubtitleTrack(_ index: Int32) {
        // Clear any externally-loaded subtitle file first.
        subtitleURL  = nil
        subtitleEngine.clear()
        subtitleOverlay.setText(nil)
        UserDefaults.standard.removeObject(forKey: subtitleKey)

        mediaPlayer.currentVideoSubTitleIndex = index
        activeInternalTrackIndex = index
    }

    private func downloadAndLoadSubtitle(from remoteURL: URL) {
        let task = URLSession.shared.downloadTask(with: remoteURL) { [weak self] tempURL, _, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    let alert = UIAlertController(title: "Download Failed",
                                                  message: error.localizedDescription,
                                                  preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
                return
            }
            guard let tempURL else { return }
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(remoteURL.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: tempURL, to: dest)
            DispatchQueue.main.async { self.loadSubtitleFile(dest) }
        }
        task.resume()
    }

    private func savePosition() {
        // Before the first frame (or while the resume prompt is up) the playhead is 0:
        // writing it would erase the saved resume point.
        guard hasStartedPlaying, hasAttemptedResume, !isShowingResumePrompt else { return }
        let p = progressFraction
        if p > 0.01 && p < 0.99 { UserDefaults.standard.set(p, forKey: resumeKey) }
        else { UserDefaults.standard.removeObject(forKey: resumeKey) }
        // Force an immediate disk write — critical when called from a background/terminate
        // notification where the OS may suspend the process moments later.
        UserDefaults.standard.synchronize()
        // Broadcast progress so the Continue Watching shelf can update its bar.
        onPlaybackProgress?(mediaURL, p)
        onPlaybackTime?(lastGoodMs, durationMs, !mediaPlayer.isPlaying || isReconnecting)
    }

    /// Clears the persisted resume position for this file. `resumeKey` itself is
    /// private, so this internal wrapper lets ResumePlaybackOverlayView.swift
    /// (a separate file) clear it on "Start Over" without widening resumeKey's access.
    func clearSavedResumePosition() {
        UserDefaults.standard.removeObject(forKey: resumeKey)
    }

    // MARK: - App lifecycle observers (background / terminate → persist position)

    /// Registers for the two notifications that fire when the user leaves the app
    /// without going through the normal dismiss flow (home button, swipe up, force-kill).
    private func registerAppLifecycleObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(self,
                       selector: #selector(appDidEnterBackground),
                       name: UIApplication.didEnterBackgroundNotification,
                       object: nil)
        nc.addObserver(self,
                       selector: #selector(appWillTerminate),
                       name: UIApplication.willTerminateNotification,
                       object: nil)
    }

    private func removeAppLifecycleObservers() {
        NotificationCenter.default.removeObserver(
            self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.removeObserver(
            self, name: UIApplication.willTerminateNotification, object: nil)
    }

    /// Called when the user presses the home button or swipes the app away.
    /// This fires reliably even when the OS subsequently kills the process.
    @objc private func appDidEnterBackground() {
        savePosition()
    }

    /// Called when the app is about to be terminated by the OS.
    /// Not guaranteed on every kill, but covers the common case of a Settings-initiated
    /// quit and orderly shutdowns.
    @objc private func appWillTerminate() {
        savePosition()
    }

    // MARK: - Auto-save timer
    private func startAutoSaveTimer() {
        stopAutoSaveTimer()
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.savePosition()
        }
    }
    private func stopAutoSaveTimer() { autoSaveTimer?.invalidate(); autoSaveTimer = nil }

    // MARK: - Display link
    private func startDisplayLink() {
        displayLink?.invalidate()
        displayLink = CADisplayLink(target: self, selector: #selector(displayTick))
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        displayLink?.add(to: .main, forMode: .common)
    }
    private func stopDisplayLink() { displayLink?.invalidate(); displayLink = nil }

    @objc private func displayTick() {
        guard !isSeeking else { return }
        tickNextEpisodeOverlay()
        nextCapsule.configure(title: nextEpisodeURL == nil ? nil : (nextEpisodeTitle ?? "Next Episode"))
        refreshTimeline()
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        guard !isDismissing else { return }
        if optionsCard != nil { dismissOptionsCard() }
        backdropTask?.cancel()
        stopAutoSaveTimer()
        savePosition()                          // also fires onPlaybackProgress
        if progressFraction >= 0.90 {
            onPlaybackFinished?(mediaURL)       // user watched to the end
        }
        mediaPlayer.stop()
        requestPlayerDismiss()
    }

    /// Central dismiss path for every "the player should close now" trigger —
    /// the close button, video-ended-with-no-next-episode, a genuine
    /// `.stopped` state, the sleep timer, and the playback-error alert.
    /// Routes through here instead of calling `dismiss(animated:)` directly:
    /// `dismiss` called on a view controller that currently has a presented
    /// child (episode browser, sleep-timer sheet, this same error alert…)
    /// only dismisses that child, not self. Calling it blind used to leave
    /// `isDismissing` latched `true` with the player still on screen and
    /// every subsequent close attempt silently no-op'd by `guard
    /// !isDismissing` — this cascades through the presented child first so
    /// the flag is only set once the player is actually going to close.
    private func requestPlayerDismiss(completion: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        if let presented = presentedViewController {
            presented.dismiss(animated: false) { [weak self] in
                self?.dismiss(animated: true, completion: completion)
            }
        } else {
            dismiss(animated: true, completion: completion)
        }
    }

    /// Browser hand-off failed (error or open timeout): close quietly, then let the
    /// browser play the video in the page instead.
    private func failToCaller() {
        guard !isDismissing, let fail = onPlaybackFailed else { return }
        onPlaybackFailed = nil
        openTimeoutTimer?.invalidate(); openTimeoutTimer = nil
        stopDisplayLink(); stopAutoSaveTimer()
        UserDefaults.standard.removeObject(forKey: resumeKey)
        requestPlayerDismiss(completion: fail)
        mediaPlayer.stop()
    }

    @objc private func nextTapped() { advanceToNextEpisode(); showControls() }

    @objc private func togglePlay() {
        impactMedium.impactOccurred()
        mediaPlayer.isPlaying ? mediaPlayer.pause() : mediaPlayer.play()
        showControls()
    }

    @objc private func skipBack()    { impactLight.impactOccurred(); seekTo(ms: currentPlaybackMs - 10_000); showControls() }
    @objc private func skipForward() { impactLight.impactOccurred(); seekTo(ms: currentPlaybackMs + 10_000); showControls() }

    @objc private func toggleLock() {
        impactMedium.impactOccurred()
        isLocked = !isLocked
        let icon = isLocked ? "lock.fill" : "lock.open"
        lockButton.setImage(UIImage(systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)), for: .normal)
        lockButton.tintColor = PlayerTheme.accent; lockButton.alpha = isLocked ? 1 : 0.85
        let on = !isLocked
        [closeButton, playButton, skipBackButton, skipFwdButton,
         seekBar, subtitleBtn, airplayBtn, pipButton, aspectBtn, sleepBtn, settingsBtn,
         speedButton, nextCapsule
        ].forEach { $0.isUserInteractionEnabled = on }
    }

    @objc private func cycleSpeed() {
        speedIndex = (speedIndex + 1) % playbackSpeeds.count
        setSpeed(playbackSpeeds[speedIndex])
        showControls()
    }

    /// Single entry point so the speed chip and the options card stay in sync.
    private func setSpeed(_ speed: Float) {
        if let i = playbackSpeeds.firstIndex(where: { abs($0 - speed) < 0.01 }) { speedIndex = i }
        mediaPlayer.rate = speed
        speedButton.configuration?.title = speed == 1.0 ? "1×" : String(format: "%.2g×", speed)
    }

    @objc private func cycleAspect() { setAspect(index: (aspectIndex + 1) % aspectRatios.count) }

    private func setAspect(index: Int) {
        aspectIndex = index
        let ratio = aspectRatios[aspectIndex]
        aspectBtn.configuration?.title = ratio.label
        if let val = ratio.vlcValue {
            mediaPlayer.videoAspectRatio = UnsafeMutablePointer(mutating: (val as NSString).utf8String)
        } else { mediaPlayer.videoAspectRatio = nil }
        showControls()
    }

    @objc private func showSleepTimer() {
        let alert = UIAlertController(title: "Sleep Timer", message: nil, preferredStyle: .actionSheet)
        [("Off", 0.0), ("5 min", 300.0), ("15 min", 900.0), ("30 min", 1800.0), ("1 hour", 3600.0)].forEach { title, t in
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in self?.setSleepTimer(interval: t) })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.overrideUserInterfaceStyle = .dark
        alert.view.tintColor = PlayerTheme.accent
        if let pop = alert.popoverPresentationController {
            pop.sourceView = sleepBtn
            pop.sourceRect = sleepBtn.bounds
        }
        present(alert, animated: true); showControls()
    }

    private func setSleepTimer(interval: TimeInterval) {
        sleepTimer?.invalidate(); sleepTimer = nil; PlayerTheme.setChipActive(sleepBtn, false)
        guard interval > 0 else { return }
        PlayerTheme.setChipActive(sleepBtn, true)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, !self.isDismissing else { return }
            self.stopAutoSaveTimer(); self.savePosition()
            self.mediaPlayer.stop()
            self.requestPlayerDismiss()
        }
    }

    // MARK: - Subtitle Actions
    @objc private func subtitleBtnTapped() {
        impactLight.impactOccurred()
        presentOptionsCard(tab: 0)
    }

    private func promptSubtitleURL() {
        let alert = UIAlertController(title: "Load Subtitle from URL",
                                      message: "Enter a direct link to a .srt or .vtt file",
                                      preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = "https://example.com/subtitle.srt"
            tf.keyboardType = .URL; tf.autocorrectionType = .no
            tf.autocapitalizationType = .none; tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Load", style: .default) { [weak self] _ in
            guard let self,
                  let raw = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let remoteURL = URL(string: raw) else { return }
            self.downloadAndLoadSubtitle(from: remoteURL)
        })
        present(alert, animated: true)
    }

    // MARK: - Options card (stream-player style)
    private func presentOptionsCard(tab: Int = 0) {
        guard optionsCard == nil else { return }
        let card = PlayerOptionsCardView(initialTab: tab)
        card.provider = { [weak self] in self?.optionsTabs() ?? [] }
        card.onClose  = { [weak self] in self?.dismissOptionsCard() }
        optionsCard = card
        controlsPinned = true
        card.show(in: view)
        showControls()
    }

    private func dismissOptionsCard() {
        optionsCard?.hide(); optionsCard = nil
        controlsPinned = false
        scheduleHideControls()
    }

    private func optionsTabs() -> [PlayerOptionsCardView.Tab] {
        typealias R = PlayerOptionsCardView.Row

        var sub: [R] = [
            R(title: "Off", selected: subtitleURL == nil && activeInternalTrackIndex == -1) {
                self.selectInternalSubtitleTrack(-1) }
        ]
        if let u = subtitleURL {
            sub.append(R(title: u.lastPathComponent, detail: "Loaded file", selected: true) {})
        }
        for t in internalSubtitleTracks {
            sub.append(R(title: t.name, detail: "Embedded in the video",
                         selected: t.index == activeInternalTrackIndex) {
                self.selectInternalSubtitleTrack(t.index) })
        }
        sub += [
            R(title: "Load from Files", symbol: "folder.fill", closes: true) { self.presentSubtitlePicker() },
            R(title: "Load from URL", symbol: "link", closes: true) { self.promptSubtitleURL() },
            R(title: "Download Subtitle", symbol: "arrow.down.circle.fill", closes: true) {
                SubtitleDownloadBridge.present(from: self,
                    movieName: self.mediaURL.deletingPathExtension().lastPathComponent, delegate: self) },
            R(title: "Subtitle style & position…", symbol: "slider.horizontal.3", closes: true) {
                self.showSubtitleSettings() },
        ]

        var audio: [R] = []
        if let names = mediaPlayer.audioTrackNames as? [String],
           let idx = mediaPlayer.audioTrackIndexes as? [NSNumber] {
            for (n, i) in zip(names, idx) {
                audio.append(R(title: n, selected: i.int32Value == mediaPlayer.currentAudioTrackIndex) {
                    self.mediaPlayer.currentAudioTrackIndex = i.int32Value })
            }
        }

        var disp: [R] = aspectRatios.enumerated().map { i, a in
            R(title: a.label, detail: "Aspect ratio", selected: i == aspectIndex) { self.setAspect(index: i) }
        }
        disp += playbackSpeeds.map { sp in
            R(title: sp == 1 ? "1× Normal" : String(format: "%.2g×", sp), detail: "Speed",
              selected: abs(mediaPlayer.rate - sp) < 0.01) { self.setSpeed(sp) }
        }
        disp.append(R(title: "Open URL", symbol: "link", closes: true) { self.promptOpenURL() })
        if let pip = pipController {
            disp.append(R(title: "Picture in Picture", symbol: "pip.enter", closes: true) { pip.startPictureInPicture() })
        }
        disp.append(R(title: isDragHandleHidden ? "Show Subtitle Handle" : "Hide Subtitle Handle",
                      symbol: "arrow.up.and.down.and.arrow.left.and.right") { self.toggleDragHandleVisibility() })

        return [
            .init(title: "Subtitles" + (internalSubtitleTracks.isEmpty ? "" : " · \(internalSubtitleTracks.count)"), rows: sub),
            .init(title: "Audio" + (audio.isEmpty ? "" : " · \(audio.count)"), rows: audio,
                  footnote: audio.count < 2 ? "No other audio tracks in this file." : nil),
            .init(title: "Display", rows: disp),
        ]
    }

    // MARK: - Subtitle Settings
    @objc private func showSubtitleSettings() {
        let vc = SubtitleSettingsSheetVC(
            fontSize:    subtitleFontSize,
            bgOpacity:   subtitleBgOpacity,
            delayMicros: subtitleDelayMicros,
            fontColor:   subtitleFontColor,
            positionX:   subtitlePositionX,
            positionY:   subtitlePositionY
        )

        vc.onFontSizeChanged = { [weak self] size in
            guard let self else { return }
            self.subtitleFontSize         = size
            self.subtitleOverlay.fontSize = self.subtitlePtSize(for: size)
        }
        vc.onFontColorChanged = { [weak self] color in
            guard let self else { return }
            self.subtitleFontColor            = color
            self.subtitleOverlay.fontColorHex = color
        }
        vc.onBgOpacityChanged = { [weak self] opacity in
            guard let self else { return }
            self.subtitleBgOpacity        = opacity
            self.subtitleOverlay.bgOpacity = opacity
        }
        vc.onDelayChanged = { [weak self] micros in
            guard let self else { return }
            self.subtitleDelayMicros    = micros
            self.subtitleEngine.delayMs = Int32(micros / 1_000)
        }
        // Live 2D position preview — overlay moves instantly while picker is open.
        vc.onPositionChanged = { [weak self] x, y in
            self?.applySubtitlePosition(x: x, y: y)
        }
        // Apply — persist everything when the user taps Apply.
        vc.onApply = { [weak self] fontSize, bgOpacity, delayMicros, fontColor, posX, posY in
            guard let self else { return }
            self.subtitleFontSize    = fontSize
            self.subtitleBgOpacity   = bgOpacity
            self.subtitleDelayMicros = delayMicros
            self.subtitleFontColor   = fontColor

            self.subtitleOverlay.fontSize     = self.subtitlePtSize(for: fontSize)
            self.subtitleOverlay.bgOpacity    = bgOpacity
            self.subtitleOverlay.fontColorHex = fontColor
            self.subtitleEngine.delayMs       = Int32(delayMicros / 1_000)
            self.applySubtitlePosition(x: posX, y: posY)

            let d = UserDefaults.standard
            d.set(fontSize,        forKey: SubtitlePrefKeys.fontSize)
            d.set(bgOpacity,       forKey: SubtitlePrefKeys.bgOpacity)
            d.set(delayMicros,     forKey: SubtitlePrefKeys.delayMicros)
            d.set(fontColor,       forKey: SubtitlePrefKeys.fontColor)
            d.set(Double(posX),    forKey: SubtitlePrefKeys.positionX)
            d.set(Double(posY),    forKey: SubtitlePrefKeys.positionY)
        }

        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents               = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 22
        }
        present(nav, animated: true); showControls()
    }

    // MARK: - Seek bar
    @objc private func seekBegan() {
        isSeeking = true; hideTimer?.invalidate()
        PlayerTheme.style(seekBar, scrubbing: true)
        UIView.animate(withDuration: 0.15) { self.seekTooltip.alpha = 1 }
    }
    @objc private func seekChanged() {
        let dur = durationMs
        let time: String
        if dur > 0 {
            // Labels follow the thumb exactly; VLC itself is moved at most 4× a second
            // (a seek per pixel floods it and makes the picture lag behind).
            let ms  = Int64(Double(seekBar.value) * Double(dur))
            let now = CACurrentMediaTime()
            if now - lastScrubSeekAt > 0.25 {
                lastScrubSeekAt = now
                clock.seek(to: ms, at: now)
                mediaPlayer.time = VLCTime(int: Int32(clamping: ms))
            }
            time = formatTime(Int32(clamping: ms))
            timeLabel.text   = time
            remainLabel.text = "-" + formatTime(Int32(clamping: max(0, dur - ms)))
        } else {
            mediaPlayer.position = seekBar.value
            time = formatTime(mediaPlayer.time.intValue)
            timeLabel.text   = time
            remainLabel.text = "-" + formatTime(mediaPlayer.remainingTime?.intValue ?? 0)
        }
        seekTooltip.text   = time
        let trackRect  = seekBar.trackRect(forBounds: seekBar.bounds)
        let thumbRect  = seekBar.thumbRect(forBounds: seekBar.bounds, trackRect: trackRect, value: seekBar.value)
        let thumbMidX  = seekBar.convert(thumbRect, to: view).midX
        let seekMidY   = seekBar.convert(seekBar.bounds, to: view).minY - 20
        // Frame-based positioning (TAMIC=true): set both size and position atomically.
        seekTooltip.frame = CGRect(x: thumbMidX - 32, y: seekMidY - 12, width: 64, height: 24)
    }
    @objc private func seekEnded() {
        isSeeking = false
        let dur = durationMs
        if dur > 0 { seekTo(ms: Int64(Double(seekBar.value) * Double(dur))) }
        savePosition()
        PlayerTheme.style(seekBar, scrubbing: false)
        UIView.animate(withDuration: 0.2) { self.seekTooltip.alpha = 0 }
        showControls()
    }

    // MARK: - Gestures
    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        videoView.addGestureRecognizer(tap)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        videoView.addGestureRecognizer(doubleTap)
        tap.require(toFail: doubleTap)
        let hPan = UIPanGestureRecognizer(target: self, action: #selector(handleHorizontalPan(_:)))
        hPan.delegate = self; hPanRecognizer = hPan
        videoView.addGestureRecognizer(hPan)
        let vPan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        vPan.delegate = self
        videoView.addGestureRecognizer(vPan)
    }

    @objc private func handleTap() {
        guard !isLocked else { return }
        controlsVisible ? hideControls() : showControls()
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        guard !isLocked else { return }
        let forward = g.location(in: videoView).x > videoView.bounds.midX
        seekTo(ms: currentPlaybackMs + (forward ? 10_000 : -10_000))
        showSeekFlash(forward: forward, seconds: 10)
        impactLight.impactOccurred(); showControls()
    }

    @objc private func handleHorizontalPan(_ g: UIPanGestureRecognizer) {
        guard !isLocked else { return }
        switch g.state {
        case .began:
            hPanStartPositionMs  = Int32(clamping: currentPlaybackMs)
            hPanLastShownSeconds = 0
            hideControls()   // swipe = clean screen: only the seek bubble shows
        case .changed:
            let dx       = g.translation(in: videoView).x
            let deltaSec = Int(dx * hPanSecsPerPoint)
            guard deltaSec != hPanLastShownSeconds else { return }
            hPanLastShownSeconds = deltaSec
            let durationMs = Int32(mediaPlayer.media?.length.intValue ?? 0)
            guard durationMs > 0 else { return }
            let newMs = max(0, min(Int32(hPanStartPositionMs) + Int32(deltaSec * 1000), durationMs))
            seekTo(ms: Int64(newMs))
            let absSec = abs(deltaSec); let sign = deltaSec >= 0 ? "+" : "-"
            seekPanTimeLabel.text  = formatTime(newMs)
            seekPanDeltaLabel.text = "\(sign)\(absSec)s"
            seekPanDeltaLabel.textColor = PlayerTheme.accent
            let trackW = seekPanProgressTrack.bounds.width.isNormal
                ? seekPanProgressTrack.bounds.width : CGFloat(200 - 28)
            let frac = CGFloat(newMs) / CGFloat(max(durationMs, 1))
            seekPanProgressConstraint?.constant = trackW * frac
            UIView.animate(withDuration: 0.06) { self.seekPanProgressTrack.layoutIfNeeded() }
            showSeekPanOverlay(); impactLight.impactOccurred()
        case .ended, .cancelled, .failed:
            hideSeekPanOverlay()
        default: break
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !isLocked else { return }
        let location    = g.location(in: videoView)
        let translation = g.translation(in: videoView)
        let isRightSide = location.x > videoView.bounds.midX
        switch g.state {
        case .began:
            swipeStartBrightness = UIScreen.main.brightness
            swipeStartVolume     = AVAudioSession.sharedInstance().outputVolume
            hideControls()   // only the brightness / volume pill shows while swiping
        case .changed:
            let delta = Float(-translation.y / videoView.bounds.height)
            if isRightSide {
                let v = max(0, min(1, swipeStartVolume + delta))
                setSystemVolume(v)
                let icon = v == 0 ? "speaker.slash.fill" : v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"
                showVolumeHUD(icon: icon, value: v)
            } else {
                let b = max(0, min(1, swipeStartBrightness + CGFloat(delta)))
                UIScreen.main.brightness = b
                showBrightnessHUD(icon: b < 0.35 ? "sun.min.fill" : "sun.max.fill", value: Float(b))
            }
        default: break
        }
    }

    // MARK: - System volume helper
    private lazy var volumeView: MPVolumeView = {
        let v = MPVolumeView(frame: .zero); v.isHidden = true; view.addSubview(v); return v
    }()

    private func setSystemVolume(_ value: Float) {
        if let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { slider.value = value }
        }
    }

    // MARK: - Seek flash (ripple)
    private func showSeekFlash(forward: Bool, seconds: Int) {
        let pill = UIView()
        pill.backgroundColor    = UIColor(white: 0.0, alpha: 0.45)
        pill.layer.borderWidth  = 1
        pill.layer.borderColor  = DS.border.cgColor
        pill.clipsToBounds      = true
        let pillBlur = PlayerTheme.glass(.systemUltraThinMaterialDark)
        pillBlur.isUserInteractionEnabled = false
        pillBlur.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(pillBlur)
        NSLayoutConstraint.activate([
            pillBlur.topAnchor.constraint(equalTo: pill.topAnchor), pillBlur.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
            pillBlur.leadingAnchor.constraint(equalTo: pill.leadingAnchor), pillBlur.trailingAnchor.constraint(equalTo: pill.trailingAnchor),
        ])
        pill.layer.cornerRadius = 22
        pill.layer.cornerCurve  = .continuous
        pill.translatesAutoresizingMaskIntoConstraints = false

        let cfg  = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        let icon = UIImageView(image: UIImage(
            systemName: forward ? "goforward.\(seconds)" : "gobackward.\(seconds)",
            withConfiguration: cfg))
        icon.tintColor   = PlayerTheme.accent; icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        let secLabel = UILabel()
        secLabel.text  = (forward ? "+" : "-") + "\(seconds)s"
        secLabel.font  = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        secLabel.textColor = .white
        secLabel.textAlignment = .center
        secLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [icon, secLabel])
        stack.axis = .horizontal; stack.alignment = .center; stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(stack)
        view.addSubview(pill)

        NSLayoutConstraint.activate([
            pill.widthAnchor.constraint(equalToConstant: 120),
            pill.heightAnchor.constraint(equalToConstant: 44),
            forward ? pill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -36)
                    : pill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 36),
            pill.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26),
        ])

        pill.alpha = 0; pill.transform = CGAffineTransform(scaleX: 0.80, y: 0.80)
        UIView.animate(withDuration: 0.20, delay: 0,
                       usingSpringWithDamping: 0.60, initialSpringVelocity: 0.5,
                       options: .beginFromCurrentState) {
            pill.alpha = 1; pill.transform = .identity
        }
        UIView.animate(withDuration: 0.22, delay: 0.28, options: .curveEaseIn) {
            pill.alpha = 0; pill.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
        } completion: { _ in pill.removeFromSuperview() }
    }

    // MARK: - Helpers
    private func pin(_ child: UIView, to parent: UIView, inset: CGFloat = 0) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    private func styleIconButton(_ btn: UIButton, icon: String, size: CGFloat, padding: CGFloat = 20) {
        let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        btn.setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        btn.tintColor = .white; btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: size + padding),
            btn.heightAnchor.constraint(equalToConstant: size + padding),
        ])
    }

    private func thumbImage(radius: CGFloat) -> UIImage {
        let size = CGSize(width: radius * 2, height: radius * 2)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            PlayerTheme.accent.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
        }
    }

    private func makeGradientView(top: Bool) -> UIView {
        let v = UIView(); v.translatesAutoresizingMaskIntoConstraints = false
        v.isUserInteractionEnabled = false
        let g = CAGradientLayer()
        g.colors = top
            ? [UIColor.black.withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor]
            : [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.6).cgColor]
        g.frame = .zero; v.layer.addSublayer(g); return v
    }

    private func formatTime(_ ms: Int32) -> String {
        let s = Int(abs(ms)) / 1000
        let m = s / 60; let h = m / 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m % 60, s % 60)
                     : String(format: "%d:%02d", m, s % 60)
    }
    // MARK: - Internal subtitle track discovery

    /// Reads VLC's subtitle track list and caches it in `internalSubtitleTracks`.
    /// VLC exposes tracks as parallel arrays of names (`[Any]`) and indexes (`[Any]`).
    /// The first entry is always the "Disable" pseudo-track (index -1); we skip it here
    /// and instead show a dedicated "Disable" option in the UI.
    private func refreshInternalSubtitleTracks() {
        guard let names   = mediaPlayer.videoSubTitlesNames   as? [String],
              let indexes = mediaPlayer.videoSubTitlesIndexes as? [NSNumber],
              names.count == indexes.count else { return }

        var tracks: [(name: String, index: Int32)] = []
        for (name, number) in zip(names, indexes) {
            let idx = number.int32Value
            if idx == -1 { continue }   // skip the built-in "Disable" entry
            tracks.append((name: name, index: idx))
        }
        internalSubtitleTracks = tracks
    }
}

// MARK: - VLCMediaPlayerDelegate
extension VLCPlayerViewController: VLCMediaPlayerDelegate {

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        // The CADisplayLink is only running while the player is playing.
        // This delegate fires for every position change — including seeks made
        // while paused — so we use it to keep all time UI in sync at all times.
        DispatchQueue.main.async { [weak self] in
            // While playing, the display link already refreshes every frame.
            guard let self, self.displayLink == nil else { return }
            self.refreshTimeline()
        }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = mediaPlayer.state
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch state {
            case .buffering, .opening:
                break

            case .playing:
                if self.isReconnecting { self.reconnectSucceeded() }
                self.hasStartedPlaying = true
                self.openTimeoutTimer?.invalidate(); self.openTimeoutTimer = nil
                self.setBackdrop(visible: false)
                self.startDisplayLink()
                let cfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .medium)
                self.playButton.setImage(UIImage(systemName: "pause.fill", withConfiguration: cfg), for: .normal)
                self.scheduleHideControls()
                self.startAutoSaveTimer()

                // Populate internal subtitle tracks on first play only (they're not
                // available until VLC has parsed the media container).
                if self.internalSubtitleTracks.isEmpty {
                    self.refreshInternalSubtitleTracks()
                }

                guard !self.hasAttemptedResume else { return }
                self.hasAttemptedResume = true
                var pos = self.pendingResumePosition
                // A server-side resume point (Jellyfin) wins over the local one.
                let durMs = self.durationMs
                if let ms = self.startAtMs, ms > 0, durMs > 0 {
                    let f = Float(Double(ms) / Double(durMs))
                    if f > 0.01 && f < 0.97 { pos = f }
                }
                guard pos > 0.01 else { return }
                self.mediaPlayer.pause()

                let durationMs  = self.mediaPlayer.media?.length.intValue ?? 0
                let elapsedSec  = Int(pos * Float(max(durationMs, 0))) / 1000
                let h = elapsedSec / 3600; let m = (elapsedSec % 3600) / 60; let s = elapsedSec % 60
                let timestamp = h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                                      : String(format: "%d:%02d", m, s)

                self.showResumePlaybackOverlay(position: pos, timestamp: timestamp)

            case .paused:
                self.setBackdrop(visible: true)
                self.stopDisplayLink(); self.stopAutoSaveTimer()
                self.refreshTimeline()
                self.savePosition()   // reports the pause with the exact position
                let cfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .medium)
                self.playButton.setImage(UIImage(systemName: "play.fill", withConfiguration: cfg), for: .normal)
                self.showControls()

            case .ended:
                // Browser hand-off that "ended" without ever showing a frame (HTML stub, 0-byte file).
                if self.onPlaybackFailed != nil, !self.hasStartedPlaying {
                    self.failToCaller()
                    return
                }
                // A network stream that "ends" well before its length is a dropped
                // connection, not the end of the video: reconnect, keep the resume point.
                if self.shouldReconnectAfterEnd {
                    self.handleStreamFailure()
                    return
                }
                self.playedToEnd = true
                self.stopDisplayLink(); self.stopAutoSaveTimer()
                UserDefaults.standard.removeObject(forKey: self.resumeKey)
                // Bug 4 fix: onPlaybackFinished fires only when there is NO next episode.
                // When auto-advancing, onNextEpisode (wired in presentPlayerWithNextEpisode)
                // marks the episode watched and calls persist() — firing onPlaybackFinished
                // here too causes a double-persist and a mid-transition library reload that
                // can crash the player presentation.
                if self.nextEpisodeURL != nil {
                    self.advanceToNextEpisode()   // onNextEpisode handles the watched mark
                } else {
                    self.onPlaybackFinished?(self.mediaURL)
                    self.requestPlayerDismiss()
                }

                case .stopped:
                    self.stopDisplayLink(); self.stopAutoSaveTimer()
                    guard !self.isShowingErrorAlert else { return }
                    guard !self.isDismissing else { return }
                    guard !self.isReconnecting else { return }
                    // pendingSwitchStops is incremented by switchToURL() before
                    // calling mediaPlayer.stop(). The .stopped delegate is
                    // dispatched asynchronously, so we consume one count here —
                    // decrementing rather than clearing a Bool means a second
                    // switch made before the first .stopped arrives still gets
                    // its own stop correctly absorbed instead of falling through
                    // to a real dismiss.
                    if self.pendingSwitchStops > 0 {
                        self.pendingSwitchStops -= 1
                        return
                    }
                    self.requestPlayerDismiss()

            case .error:
                // Opened from the browser and never played: hand back to the page's player.
                if self.onPlaybackFailed != nil, !self.hasStartedPlaying {
                    self.failToCaller()
                    return
                }
                guard !self.isDismissing else { return }   // already closing (e.g. after a hand-off failure)
                if self.canReconnect && (self.hasStartedPlaying || self.isReconnecting) {
                    self.handleStreamFailure()
                    return
                }
                self.stopDisplayLink(); self.stopAutoSaveTimer()
                self.controlsPinned = true; self.hideTimer?.invalidate()
                self.controlsVisible = false; self.showControls()
                self.isShowingErrorAlert = true
                let alert = UIAlertController(title: "Playback Error",
                    message: "Unable to play this media. Check the file or stream URL.",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Close", style: .default) { [weak self] _ in
                    guard let self else { return }
                    self.isShowingErrorAlert = false
                    self.requestPlayerDismiss()
                })
                self.present(alert, animated: true)

            default: break
            }
        }
    }
}

// MARK: - UIGestureRecognizerDelegate
extension VLCPlayerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let vel = pan.velocity(in: videoView)
        guard vel != .zero else { return false }
        if pan === hPanRecognizer { return abs(vel.x) > abs(vel.y) }
        else                      { return abs(vel.y) > abs(vel.x) }
    }
}

// MARK: - SubtitlePickerDelegate integration
extension VLCPlayerViewController: SubtitlePickerDelegate {
    func presentSubtitlePicker() {
        let picker = SubtitlePickerViewController(currentVideoURL: mediaURL)
        picker.delegate = self
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents                                   = [.medium(), .large()]
            sheet.selectedDetentIdentifier                  = .medium
            sheet.prefersGrabberVisible                     = true
            sheet.preferredCornerRadius                     = 22
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        present(nav, animated: true)
    }

    func subtitlePicker(_ picker: SubtitlePickerViewController, didSelect url: URL?) {
        picker.navigationController?.dismiss(animated: true)
        loadSubtitleFile(url)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitleMenuSheetVC  (premium subtitle action sheet)
// MARK: ══════════════════════════════════════════════════

final class SubtitleMenuSheetVC: UIViewController {

    var onLoadFromFiles:       (() -> Void)?
    var onLoadFromURL:         (() -> Void)?
    var onDownload:            (() -> Void)?
    var onSettings:            (() -> Void)?
    var onDisable:             (() -> Void)?
    var onDismiss:             (() -> Void)?
    var loadedSubtitleName:    String?

    /// Embedded subtitle tracks reported by VLC. Empty when the file has none.
    var internalTracks: [(name: String, index: Int32)] = []
    /// The VLC track index currently active (-1 = none / using external file).
    var activeInternalTrackIndex: Int32 = -1
    /// Called when the user picks an internal track (index) or taps "Disable" (-1).
    var onSelectInternalTrack: ((Int32) -> Void)?

    private enum K {
        static let bg          = UIColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1)
        static let cardBg      = UIColor.white.withAlphaComponent(0.06)
        static let border      = UIColor.white.withAlphaComponent(0.10)
        static let rowH:   CGFloat = 64
        static let gap:    CGFloat = 10
        static let hPad:   CGFloat = 20
        static let corner: CGFloat = 18
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = K.bg
        buildUI()
    }

    private func buildUI() {
        // ── Close (✕) button ───────────────────────────────────────────────────
        let closeBtn = UIButton(type: .system)
        let closeCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: closeCfg), for: .normal)
        closeBtn.tintColor           = UIColor.white.withAlphaComponent(0.70)
        closeBtn.backgroundColor     = UIColor.white.withAlphaComponent(0.10)
        closeBtn.layer.cornerRadius  = 15
        closeBtn.layer.borderWidth   = 0.5
        closeBtn.layer.borderColor   = UIColor.white.withAlphaComponent(0.14).cgColor
        closeBtn.clipsToBounds       = true
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addTarget(self, action: #selector(didTapDismiss), for: .touchUpInside)
        view.addSubview(closeBtn)

        NSLayoutConstraint.activate([
            closeBtn.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -K.hPad),
            closeBtn.widthAnchor.constraint(equalToConstant: 30),
            closeBtn.heightAnchor.constraint(equalToConstant: 30),
        ])

        // ── Header icon + title/subtitle ──────────────────────────────────────
        let iconView = UIImageView(image: UIImage(systemName: "captions.bubble.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)))
        iconView.tintColor   = PlayerTheme.accent
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = "Subtitles"; titleLbl.font = .systemFont(ofSize: 17, weight: .bold)
        titleLbl.textColor = .white; titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let subtitleLbl = UILabel()
        subtitleLbl.text = "Manage subtitle tracks"
        subtitleLbl.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLbl.textColor = UIColor.white.withAlphaComponent(0.40)
        subtitleLbl.translatesAutoresizingMaskIntoConstraints = false

        let textStack = UIStackView(arrangedSubviews: [titleLbl, subtitleLbl])
        textStack.axis = .vertical; textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let header = UIStackView(arrangedSubviews: [iconView, textStack])
        header.axis = .horizontal; header.alignment = .center; header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false

        let sep = UIView()
        sep.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        sep.translatesAutoresizingMaskIntoConstraints = false

        let loadSubtitle: String = {
            if let name = loadedSubtitleName { return "Loaded: \(name)" }
            return "Open a local subtitle file"
        }()

        let loadRow     = makeRow(badge: "folder.fill",           badgeColor: UIColor(hex: "#3A7EFF"), title: "Load from Files",  subtitle: loadSubtitle,                    action: #selector(didTapLoad))
        let urlRow      = makeRow(badge: "link.badge.plus",       badgeColor: UIColor(hex: "#FF9500"), title: "Load from URL",    subtitle: "Paste a direct .srt / .vtt link", action: #selector(didTapLoadURL))
        let downloadRow = makeRow(badge: "arrow.down.circle.fill",badgeColor: UIColor(hex: "#9B59FF"), title: "Download Subtitle",subtitle: "Search online databases",           action: #selector(didTapDownload))
        let settingsRow = makeRow(badge: "slider.horizontal.3",   badgeColor: UIColor(hex: "#48A999"), title: "Subtitle Settings",subtitle: "Font, colour, delay & position",    action: #selector(didTapSettings))

        // ── Embedded track row (hidden when the video has no internal tracks) ──
        let trackSubtitle: String = {
            guard !internalTracks.isEmpty else { return "No embedded tracks in this file" }
            if activeInternalTrackIndex >= 0,
               let active = internalTracks.first(where: { $0.index == activeInternalTrackIndex }) {
                return "Active: \(active.name)"
            }
            return "\(internalTracks.count) track\(internalTracks.count == 1 ? "" : "s") available"
        }()
        let trackRow = makeRow(badge: "film.stack",           badgeColor: UIColor(hex: "#FF6B35"),
                               title: "Subtitle Track",       subtitle: trackSubtitle,
                               action: #selector(didTapTrack))
        trackRow.isHidden = internalTracks.isEmpty

        let divider = makeSectionDivider(label: "DESTRUCTIVE")
        let disableRow = makeRow(badge: "minus.circle.fill", badgeColor: UIColor(hex: "#FF3B30"),
                                 title: "Disable Subtitles", subtitle: "Remove the active subtitle track",
                                 action: #selector(didTapDisable), isDestructive: true)

        let stack = UIStackView(arrangedSubviews: [header, sep, loadRow, urlRow, downloadRow, settingsRow, trackRow, divider, disableRow])
        stack.axis = .vertical; stack.spacing = K.gap
        stack.setCustomSpacing(16, after: header)
        stack.setCustomSpacing(16, after: sep)
        stack.setCustomSpacing(6,  after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            sep.heightAnchor.constraint(equalToConstant: 0.5),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: K.hPad),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -K.hPad),
        ])

        // The stack is added to the view after closeBtn, so it sits above it in
        // z-order and swallows its touches despite the button being visually clear.
        // Bring closeBtn to front so it always receives taps.
        view.bringSubviewToFront(closeBtn)

        let rows = [loadRow, urlRow, downloadRow, settingsRow, trackRow, divider, disableRow]
        rows.enumerated().forEach { idx, v in
            v.alpha = 0; v.transform = CGAffineTransform(translationX: 0, y: 18)
            UIView.animate(withDuration: 0.42, delay: 0.06 + Double(idx) * 0.055,
                           usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4,
                           options: .allowUserInteraction) {
                v.alpha = v.isHidden ? 0 : 1; v.transform = .identity
            }
        }
    }

    private func makeRow(badge: String, badgeColor: UIColor, title: String, subtitle: String,
                         action: Selector, isDestructive: Bool = false) -> UIView {
        let card = UIControl()
        card.backgroundColor    = K.cardBg
        card.layer.cornerRadius = K.corner
        card.layer.borderWidth  = 0.5
        card.layer.borderColor  = K.border.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addTarget(self, action: action, for: .touchUpInside)
        card.addTarget(self, action: #selector(rowHighlight(_:)),   for: [.touchDown, .touchDragEnter])
        card.addTarget(self, action: #selector(rowUnhighlight(_:)), for: [.touchUpInside, .touchDragExit, .touchCancel])

        let badgeContainer = UIView()
        badgeContainer.backgroundColor    = badgeColor.withAlphaComponent(0.18)
        badgeContainer.layer.cornerRadius = 12
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        let badgeIcon = UIImageView(image: UIImage(systemName: badge,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)))
        badgeIcon.tintColor = badgeColor; badgeIcon.contentMode = .scaleAspectFit
        badgeIcon.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeIcon)

        let titleLbl = UILabel(); titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = isDestructive ? UIColor(hex: "#FF3B30") : .white

        let subLbl = UILabel(); subLbl.text = subtitle
        subLbl.font = .systemFont(ofSize: 12, weight: .regular)
        subLbl.textColor = UIColor.white.withAlphaComponent(0.38)

        let labelStack = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        labelStack.axis = .vertical; labelStack.spacing = 2
        labelStack.translatesAutoresizingMaskIntoConstraints = false

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        chevron.tintColor = UIColor.white.withAlphaComponent(0.25)
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(badgeContainer); card.addSubview(labelStack); card.addSubview(chevron)
        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: K.rowH),
            badgeContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            badgeContainer.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            badgeContainer.widthAnchor.constraint(equalToConstant: 40),
            badgeContainer.heightAnchor.constraint(equalToConstant: 40),
            badgeIcon.centerXAnchor.constraint(equalTo: badgeContainer.centerXAnchor),
            badgeIcon.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
            badgeIcon.widthAnchor.constraint(equalToConstant: 18),
            badgeIcon.heightAnchor.constraint(equalToConstant: 18),
            labelStack.leadingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: 12),
            labelStack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            labelStack.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),
            chevron.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
        ])
        return card
    }

    private func makeSectionDivider(label: String) -> UIView {
        let container = UIView(); container.translatesAutoresizingMaskIntoConstraints = false
        let line = UIView(); line.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        line.translatesAutoresizingMaskIntoConstraints = false
        let lbl = UILabel(); lbl.text = label
        lbl.font = .systemFont(ofSize: 10, weight: .semibold)
        lbl.textColor = UIColor.white.withAlphaComponent(0.25)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(line); container.addSubview(lbl)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 16),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
            lbl.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            lbl.widthAnchor.constraint(equalToConstant: 88),
        ])
        return container
    }

    @objc private func rowHighlight(_ sender: UIControl) {
        UIView.animate(withDuration: 0.10) { sender.backgroundColor = UIColor.white.withAlphaComponent(0.12) }
    }
    @objc private func rowUnhighlight(_ sender: UIControl) {
        UIView.animate(withDuration: 0.18) { sender.backgroundColor = K.cardBg }
    }

    @objc private func didTapLoad()     { dismiss(animated: true) { self.onLoadFromFiles?() } }
    @objc private func didTapLoadURL()  { dismiss(animated: true) { self.onLoadFromURL?()   } }
    @objc private func didTapDownload() { dismiss(animated: true) { self.onDownload?()       } }
    @objc private func didTapSettings() { dismiss(animated: true) { self.onSettings?()       } }
    @objc private func didTapDismiss()  { dismiss(animated: true) { self.onDismiss?()        } }
    @objc private func didTapDisable()  {
        let impact = UIImpactFeedbackGenerator(style: .medium); impact.impactOccurred()
        dismiss(animated: true) { self.onDisable?() }
    }

    @objc private func didTapTrack() {
        guard !internalTracks.isEmpty else { return }

        let picker = UIAlertController(title: "Subtitle Track",
                                       message: "Choose an embedded subtitle track",
                                       preferredStyle: .actionSheet)
        picker.overrideUserInterfaceStyle = .dark

        for track in internalTracks {
            let isActive = track.index == activeInternalTrackIndex
            let title    = isActive ? "✓  \(track.name)" : track.name
            picker.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.onSelectInternalTrack?(track.index)
                }
            })
        }

        // "Disable" option — turns off VLC's renderer without loading an external file.
        let disableTitle = activeInternalTrackIndex == -1 ? "✓  Off" : "Off"
        picker.addAction(UIAlertAction(title: disableTitle, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.dismiss(animated: true) {
                self.onSelectInternalTrack?(-1)
            }
        })

        picker.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        picker.view.tintColor = UIColor(hex: "#FF6B35")

        if let pop = picker.popoverPresentationController {
            pop.sourceView = view; pop.sourceRect = view.bounds
        }
        present(picker, animated: true)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitleSettingsSheetVC
// MARK: ══════════════════════════════════════════════════

/// Sheet for adjusting subtitle font size, colour, background, delay, and 2D position.
/// All font/colour/position callbacks fire live so the player responds without waiting for Apply.
final class SubtitleSettingsSheetVC: UIViewController {

    // MARK: - Callbacks
    var onFontSizeChanged:  ((Int) -> Void)?
    var onFontColorChanged: ((Int) -> Void)?
    var onBgOpacityChanged: ((Int) -> Void)?
    var onDelayChanged:     ((Int) -> Void)?
    /// Fired live while the position picker is being dragged. (fractionX, fractionY)
    var onPositionChanged:  ((CGFloat, CGFloat) -> Void)?
    /// Fired when the user taps "Apply".
    var onApply: ((_ fontSize: Int, _ bgOpacity: Int, _ delayMicros: Int,
                   _ fontColor: Int, _ positionX: CGFloat, _ positionY: CGFloat) -> Void)?

    // MARK: - Options
    private static let sizeOptions: [(label: String, value: Int)] = [
        ("Small", 75), ("Normal", 100), ("Large", 150), ("Huge", 200)
    ]
    private static let bgOptions: [(label: String, opacity: Int)] = [
        ("None", 0), ("Semi", 128), ("Black", 230)
    ]
    private static let colorPresets: [(label: String, hex: Int)] = [
        ("White",  0xFFFFFF), ("Yellow", 0xFFFF00), ("Green",  0x00FF80), ("Cyan",   0x00FFFF),
    ]

    // MARK: - State
    private var currentFontSize:    Int
    private var currentBgOpacity:   Int
    private var currentDelayMicros: Int
    private var currentFontColor:   Int
    private var currentPositionX:   CGFloat
    private var currentPositionY:   CGFloat

    // MARK: - UI
    private let sizeSegment    = UISegmentedControl(items: sizeOptions.map(\.label))
    private let bgSegment      = UISegmentedControl(items: bgOptions.map(\.label))
    private let positionPicker = SubtitlePositionPickerView()
    private let delaySlider    = UISlider()
    private let delayValueLbl  = UILabel()
    private let previewLabel   = UILabel()
    private var colorSwatches: [UIButton] = []

    // MARK: - Init
    init(fontSize: Int, bgOpacity: Int, delayMicros: Int, fontColor: Int,
         positionX: CGFloat, positionY: CGFloat) {
        currentFontSize    = fontSize
        currentBgOpacity   = bgOpacity
        currentDelayMicros = delayMicros
        currentFontColor   = fontColor
        currentPositionX   = positionX
        currentPositionY   = positionY
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Subtitle Settings"
        view.backgroundColor = UIColor(hex: "#0A0A0F")

        let ap = UINavigationBarAppearance()
        ap.configureWithOpaqueBackground()
        ap.backgroundColor = UIColor(hex: "#111118")
        ap.shadowColor     = UIColor(hex: "#2A2A3A")
        ap.titleTextAttributes = [
            .foregroundColor: UIColor(hex: "#F0F0FF"),
            .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
        ]
        navigationController?.navigationBar.standardAppearance   = ap
        navigationController?.navigationBar.scrollEdgeAppearance = ap
        navigationController?.navigationBar.compactAppearance    = ap
        navigationController?.navigationBar.tintColor = UIColor(hex: "#7B6FFF")

        let closeItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeTapped))
        closeItem.tintColor = UIColor(hex: "#7B6FFF")
        navigationItem.leftBarButtonItem = closeItem

        let applyItem = UIBarButtonItem(title: "Apply", style: .done, target: self, action: #selector(applyTapped))
        applyItem.tintColor = UIColor(hex: "#7B6FFF")
        navigationItem.rightBarButtonItem = applyItem

        buildUI(); syncControls()
    }

    // MARK: - Build UI
    private func buildUI() {
        let scroll = UIScrollView()
        scroll.backgroundColor = .clear
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])

        let content = UIStackView()
        content.axis = .vertical; content.spacing = 20
        content.isLayoutMarginsRelativeArrangement = true
        content.layoutMargins = UIEdgeInsets(top: 20, left: 20, bottom: 32, right: 20)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])

        // ── Preview strip ────────────────────────────────────────
        let previewCard = UIView()
        previewCard.backgroundColor    = UIColor(hex: "#111118")
        previewCard.layer.cornerRadius = 14
        previewCard.layer.borderColor  = UIColor(hex: "#2A2A3A").cgColor
        previewCard.layer.borderWidth  = 1
        previewCard.clipsToBounds      = true
        previewCard.translatesAutoresizingMaskIntoConstraints = false
        previewCard.heightAnchor.constraint(equalToConstant: 72).isActive = true

        previewLabel.text          = "Subtitle Preview Text"
        previewLabel.textAlignment = .center
        previewLabel.numberOfLines = 1
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewCard.addSubview(previewLabel)
        NSLayoutConstraint.activate([
            previewLabel.centerXAnchor.constraint(equalTo: previewCard.centerXAnchor),
            previewLabel.centerYAnchor.constraint(equalTo: previewCard.centerYAnchor),
            previewLabel.leadingAnchor.constraint(greaterThanOrEqualTo: previewCard.leadingAnchor, constant: 12),
            previewLabel.trailingAnchor.constraint(lessThanOrEqualTo: previewCard.trailingAnchor, constant: -12),
        ])
        content.addArrangedSubview(previewCard)

        // ── Font Size ─────────────────────────────────────────────
        content.addArrangedSubview(makeSectionLabel("Font Size"))
        styleSegment(sizeSegment)
        sizeSegment.addTarget(self, action: #selector(sizeChanged), for: .valueChanged)
        content.addArrangedSubview(sizeSegment)

        // ── Font Colour ───────────────────────────────────────────
        content.addArrangedSubview(makeSectionLabel("Font Colour"))
        let swatchRow = UIStackView(); swatchRow.axis = .horizontal; swatchRow.spacing = 10
        swatchRow.distribution = .fillEqually
        for (i, preset) in Self.colorPresets.enumerated() {
            let btn = makeColorSwatch(label: preset.label, hex: preset.hex, tag: i)
            colorSwatches.append(btn); swatchRow.addArrangedSubview(btn)
        }
        content.addArrangedSubview(swatchRow)

        // ── Background ────────────────────────────────────────────
        content.addArrangedSubview(makeSectionLabel("Background"))
        styleSegment(bgSegment)
        bgSegment.addTarget(self, action: #selector(bgChanged), for: .valueChanged)
        content.addArrangedSubview(bgSegment)

        // ── Position ──────────────────────────────────────────────
        content.addArrangedSubview(makeSectionLabel("Position"))
        positionPicker.translatesAutoresizingMaskIntoConstraints = false
        positionPicker.onFractionChanged = { [weak self] x, y in
            guard let self else { return }
            self.currentPositionX = x; self.currentPositionY = y
            self.onPositionChanged?(x, y)   // live — overlay moves instantly
        }
        content.addArrangedSubview(positionPicker)

        // ── Subtitle Delay ────────────────────────────────────────
        content.addArrangedSubview(makeSectionLabel("Subtitle Delay"))

        delayValueLbl.font          = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        delayValueLbl.textColor     = UIColor(hex: "#7B6FFF")
        delayValueLbl.textAlignment = .center
        content.addArrangedSubview(delayValueLbl)

        delaySlider.minimumValue          = -10.0
        delaySlider.maximumValue          =  10.0
        delaySlider.minimumTrackTintColor = UIColor(hex: "#7B6FFF")
        delaySlider.maximumTrackTintColor = UIColor(hex: "#2A2A3A")
        delaySlider.addTarget(self, action: #selector(delaySliderChanged), for: .valueChanged)
        content.addArrangedSubview(delaySlider)

        let tickRow = UIStackView(arrangedSubviews: [makeTickLabel("−10 s"), UIView(), makeTickLabel("+10 s")])
        tickRow.axis = .horizontal
        content.addArrangedSubview(tickRow)

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle("Reset Delay to 0", for: .normal)
        resetBtn.setTitleColor(UIColor(hex: "#7B6FFF"), for: .normal)
        resetBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        resetBtn.addTarget(self, action: #selector(resetDelay), for: .touchUpInside)
        content.addArrangedSubview(resetBtn)
    }

    // MARK: - Helpers
    private func styleSegment(_ seg: UISegmentedControl) {
        seg.selectedSegmentTintColor = UIColor(hex: "#7B6FFF")
        seg.setTitleTextAttributes([.foregroundColor: UIColor(hex: "#F0F0FF")], for: .selected)
        seg.setTitleTextAttributes([.foregroundColor: UIColor(hex: "#8888AA")], for: .normal)
        seg.backgroundColor = UIColor(hex: "#16161F")
    }

    private func makeColorSwatch(label: String, hex: Int, tag: Int) -> UIButton {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >>  8) & 0xFF) / 255.0
        let b = CGFloat( hex        & 0xFF) / 255.0
        let btn = UIButton(type: .custom); btn.tag = tag
        btn.backgroundColor = UIColor(hex: "#16161F"); btn.layer.cornerRadius = 10
        btn.clipsToBounds = true; btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let dot = UIView()
        dot.backgroundColor = UIColor(red: r, green: g, blue: b, alpha: 1)
        dot.layer.cornerRadius = 7; dot.isUserInteractionEnabled = false
        dot.translatesAutoresizingMaskIntoConstraints = false

        let lbl = UILabel(); lbl.text = label
        lbl.font = .systemFont(ofSize: 12, weight: .medium)
        lbl.textColor = UIColor(hex: "#8888AA"); lbl.textAlignment = .center
        lbl.isUserInteractionEnabled = false; lbl.translatesAutoresizingMaskIntoConstraints = false

        btn.addSubview(dot); btn.addSubview(lbl)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 14),
            dot.heightAnchor.constraint(equalToConstant: 14),
            dot.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            dot.topAnchor.constraint(equalTo: btn.topAnchor, constant: 11),
            lbl.topAnchor.constraint(equalTo: dot.bottomAnchor, constant: 4),
            lbl.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
        ])
        btn.addTarget(self, action: #selector(colorSwatchTapped(_:)), for: .touchUpInside)
        return btn
    }

    private func makeSectionLabel(_ text: String) -> UILabel {
        let l = UILabel()
        let attr = NSMutableAttributedString(string: text.uppercased())
        attr.addAttribute(.kern, value: CGFloat(0.8), range: NSRange(location: 0, length: attr.length))
        attr.addAttribute(.foregroundColor, value: UIColor(hex: "#444460"), range: NSRange(location: 0, length: attr.length))
        attr.addAttribute(.font, value: UIFont.systemFont(ofSize: 11, weight: .semibold), range: NSRange(location: 0, length: attr.length))
        l.attributedText = attr; return l
    }

    private func makeTickLabel(_ text: String) -> UILabel {
        let l = UILabel(); l.text = text
        l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        l.textColor = UIColor(hex: "#444460"); return l
    }

    // MARK: - Sync
    private func syncControls() {
        let sIdx = Self.sizeOptions.firstIndex(where: { $0.value == currentFontSize }) ?? 1
        sizeSegment.selectedSegmentIndex = sIdx
        let bIdx = Self.bgOptions.firstIndex(where: { $0.opacity == currentBgOpacity }) ?? 0
        bgSegment.selectedSegmentIndex = bIdx
        positionPicker.fractionX = currentPositionX
        positionPicker.fractionY = currentPositionY
        delaySlider.value = max(-10, min(10, Float(currentDelayMicros) / 1_000_000.0))
        updateDelayLabel(); updateSwatchSelection(); updatePreview()
    }

    private func updateDelayLabel() {
        let secs = Double(currentDelayMicros) / 1_000_000.0
        if abs(secs) < 0.05      { delayValueLbl.text = "0.0 s  (no delay)" }
        else if secs > 0         { delayValueLbl.text = String(format: "+%.1f s  (subtitles appear later)", secs) }
        else                     { delayValueLbl.text = String(format: "%.1f s  (subtitles appear earlier)", secs) }
    }

    private static let previewPtSizes: [CGFloat] = [13, 17, 23, 30]

    private func updatePreview() {
        let idx    = max(0, sizeSegment.selectedSegmentIndex)
        let ptSize = Self.previewPtSizes[min(idx, Self.previewPtSizes.count - 1)]
        let bgOp   = Self.bgOptions[max(0, bgSegment.selectedSegmentIndex)].opacity
        let r = CGFloat((currentFontColor >> 16) & 0xFF) / 255.0
        let g = CGFloat((currentFontColor >>  8) & 0xFF) / 255.0
        let b = CGFloat( currentFontColor        & 0xFF) / 255.0
        previewLabel.font = .systemFont(ofSize: ptSize, weight: .semibold)
        previewLabel.textColor       = UIColor(red: r, green: g, blue: b, alpha: 1)
        previewLabel.backgroundColor = bgOp == 0 ? .clear : UIColor.black.withAlphaComponent(CGFloat(bgOp) / 255.0)
        previewLabel.layer.cornerRadius = bgOp > 0 ? 5 : 0
        previewLabel.clipsToBounds      = bgOp > 0
    }

    private func updateSwatchSelection() {
        let accent    = UIColor(hex: "#7B6FFF")
        let accentDim = accent.withAlphaComponent(0.12)
        let elevated  = UIColor(hex: "#16161F")
        for (i, btn) in colorSwatches.enumerated() {
            let active = Self.colorPresets[i].hex == currentFontColor
            btn.layer.borderWidth = active ? 2.5 : 0
            btn.layer.borderColor = accent.cgColor
            btn.backgroundColor   = active ? accentDim : elevated
        }
    }

    // MARK: - Actions
    @objc private func sizeChanged() {
        currentFontSize = Self.sizeOptions[max(0, sizeSegment.selectedSegmentIndex)].value
        updatePreview(); onFontSizeChanged?(currentFontSize)
    }
    @objc private func bgChanged() {
        currentBgOpacity = Self.bgOptions[max(0, bgSegment.selectedSegmentIndex)].opacity
        updatePreview(); onBgOpacityChanged?(currentBgOpacity)
    }
    @objc private func colorSwatchTapped(_ sender: UIButton) {
        currentFontColor = Self.colorPresets[sender.tag].hex
        updateSwatchSelection(); updatePreview(); onFontColorChanged?(currentFontColor)
    }
    @objc private func delaySliderChanged() {
        let snapped        = (Double(delaySlider.value) * 10).rounded() / 10
        currentDelayMicros = Int(snapped * 1_000_000)
        updateDelayLabel(); onDelayChanged?(currentDelayMicros)
    }
    @objc private func resetDelay() {
        currentDelayMicros = 0; delaySlider.setValue(0, animated: true)
        updateDelayLabel(); onDelayChanged?(0)
    }
    @objc private func closeTapped() { dismiss(animated: true) }
    @objc private func applyTapped() {
        let size = Self.sizeOptions[max(0, sizeSegment.selectedSegmentIndex)].value
        let bgOp = Self.bgOptions[max(0, bgSegment.selectedSegmentIndex)].opacity
        onApply?(size, bgOp, currentDelayMicros, currentFontColor, currentPositionX, currentPositionY)
        dismiss(animated: true)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitlePositionPickerView  (2D — free drag + 3×3 presets)
// MARK: ══════════════════════════════════════════════════

/// A 16:9 mockup frame in which a subtitle pill can be dragged freely in X and Y,
/// plus a 3×3 grid of preset location buttons below.
final class SubtitlePositionPickerView: UIView {

    // MARK: - Public API

    /// Horizontal normalised position: 0.0 = left, 0.5 = centre, 1.0 = right.
    var fractionX: CGFloat = 0.5 {
        didSet { fractionX = max(0, min(1, fractionX)); setNeedsLayout() }
    }
    /// Vertical normalised position: 0.0 = top, 0.5 = middle, 1.0 = bottom.
    var fractionY: CGFloat = 1.0 {
        didSet { fractionY = max(0, min(1, fractionY)); setNeedsLayout() }
    }

    /// Called whenever the user drags the pill or taps a preset chip.
    /// Parameters: (fractionX, fractionY)
    var onFractionChanged: ((CGFloat, CGFloat) -> Void)?

    // MARK: - Constants
    private enum K {
        static let frameHeight: CGFloat = 160
        static let pillH:       CGFloat = 26
        static let pillMinW:    CGFloat = 110      // minimum pill width
        static let marginV:     CGFloat = 8        // vertical clearance inside frame
        static let marginH:     CGFloat = 10       // horizontal clearance inside frame
        static let chipH:       CGFloat = 32
        static let chipRows:    Int     = 3
        static let chipCols:    Int     = 3
        static let accent     = UIColor(hex: "#7B6FFF")
        static let bgCard     = UIColor(hex: "#111118")
        static let border     = UIColor(hex: "#2A2A3A")
        static let textPrimary = UIColor(hex: "#F0F0FF")
    }

    // MARK: - Sub-views
    private let frameBox  = UIView()       // 16:9 mockup border
    private let scanlines = UIView()       // inner tinted background
    private let pill      = UIView()       // draggable subtitle pill
    private let pillLabel = UILabel()      // "Subtitle text" inside pill

    // 3×3 preset grid: stored row by row
    // presets[row][col] = (frX, frY)
    private let presetData: [[(x: CGFloat, y: CGFloat)]] = [
        [(0, 0), (0.5, 0), (1, 0)],
        [(0, 0.5), (0.5, 0.5), (1, 0.5)],
        [(0, 1), (0.5, 1), (1, 1)],
    ]
    // 9 preset buttons flattened: [row0col0, row0col1, ..., row2col2]
    private var chipButtons: [UIButton] = []

    // Drag state
    private var dragStartFractionX: CGFloat = 0
    private var dragStartFractionY: CGFloat = 0

    // MARK: - Init
    override init(frame: CGRect) {
        super.init(frame: frame)
        buildLayout()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - intrinsicContentSize
    override var intrinsicContentSize: CGSize {
        let chipAreaH = CGFloat(K.chipRows) * K.chipH + CGFloat(K.chipRows - 1) * 8
        return CGSize(width: UIView.noIntrinsicMetric, height: K.frameHeight + 14 + chipAreaH)
    }

    // MARK: - Layout
    private func buildLayout() {
        // ── 16:9 mockup frame ───────────────────────────────────────────────────
        frameBox.backgroundColor    = UIColor.white.withAlphaComponent(0.04)
        frameBox.layer.cornerRadius = 10
        frameBox.layer.borderWidth  = 1
        frameBox.layer.borderColor  = K.border.cgColor
        frameBox.clipsToBounds      = true
        frameBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(frameBox)

        scanlines.backgroundColor = UIColor(white: 0.06, alpha: 1)
        scanlines.translatesAutoresizingMaskIntoConstraints = false
        frameBox.addSubview(scanlines)

        // ── Pill (manual frame positioning in layoutSubviews) ───────────────────
        pill.backgroundColor    = K.accent.withAlphaComponent(0.85)
        pill.layer.cornerRadius = K.pillH / 2
        pill.clipsToBounds      = true
        frameBox.addSubview(pill)

        pillLabel.text          = "Subtitle text"
        pillLabel.font          = .systemFont(ofSize: 13, weight: .semibold)
        pillLabel.textColor     = .white
        pillLabel.textAlignment = .center
        pillLabel.frame         = CGRect(x: 10, y: 0, width: K.pillMinW - 20, height: K.pillH)
        pill.addSubview(pillLabel)

        // ── Chip grid ───────────────────────────────────────────────────────────
        // Three rows, each a horizontal UIStackView; all inside a vertical stack.
        var rowViews: [UIView] = []
        for row in 0 ..< K.chipRows {
            let rowStack = UIStackView(); rowStack.axis = .horizontal
            rowStack.spacing = 8; rowStack.distribution = .fillEqually
            for col in 0 ..< K.chipCols {
                let (fx, fy) = presetData[row][col]
                let btn = makeChip(fractionX: fx, fractionY: fy)
                chipButtons.append(btn)
                rowStack.addArrangedSubview(btn)
            }
            rowViews.append(rowStack)
        }
        let chipStack = UIStackView(arrangedSubviews: rowViews)
        chipStack.axis = .vertical; chipStack.spacing = 8
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chipStack)

        // ── Auto Layout anchors ─────────────────────────────────────────────────
        NSLayoutConstraint.activate([
            // Frame box: full width, fixed height
            frameBox.topAnchor.constraint(equalTo: topAnchor),
            frameBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            frameBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            frameBox.heightAnchor.constraint(equalToConstant: K.frameHeight),

            // Scanlines fill the frame
            scanlines.topAnchor.constraint(equalTo: frameBox.topAnchor),
            scanlines.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor),
            scanlines.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor),
            scanlines.bottomAnchor.constraint(equalTo: frameBox.bottomAnchor),

            // Chip grid below the frame
            chipStack.topAnchor.constraint(equalTo: frameBox.bottomAnchor, constant: 14),
            chipStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            chipStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        // ── Pan gesture on the frame ────────────────────────────────────────────
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        frameBox.addGestureRecognizer(pan)
        frameBox.isUserInteractionEnabled = true
    }

    // MARK: - Pill placement (manual frame — avoids Auto Layout complexity for 2D)
    override func layoutSubviews() {
        super.layoutSubviews()
        updatePillFrame()
        updateChipSelection()
    }

    private func updatePillFrame() {
        let fw = frameBox.bounds.width
        let fh = K.frameHeight
        guard fw > 0 else { return }

        let pillW = max(K.pillMinW, pillLabel.intrinsicContentSize.width + 20)
        let clampedW = min(pillW, fw - K.marginH * 2)

        let usableW = max(0, fw - clampedW - K.marginH * 2)
        let usableH = max(0, fh - K.pillH  - K.marginV * 2)

        let x = K.marginH + fractionX * usableW
        let y = K.marginV + fractionY * usableH

        pill.frame = CGRect(x: x, y: y, width: clampedW, height: K.pillH)
        pillLabel.frame = CGRect(x: 10, y: 0, width: clampedW - 20, height: K.pillH)
    }

    private func springToPill(animated: Bool) {
        guard animated, window != nil else {
            setNeedsLayout(); layoutIfNeeded(); return
        }
        UIView.animate(withDuration: 0.24, delay: 0,
                       usingSpringWithDamping: 0.75, initialSpringVelocity: 0.4,
                       options: .beginFromCurrentState) {
            self.layoutIfNeeded()
        }
    }

    // MARK: - Chip factory
    /// Tag encoding: fractionX and fractionY multiplied by 10 and packed.
    /// tag = Int(frX * 10) * 100 + Int(frY * 10)   → range 0…110
    private func makeChip(fractionX fx: CGFloat, fractionY fy: CGFloat) -> UIButton {
        let btn = UIButton(type: .custom)
        // Emoji/unicode label: arrow corners and cardinals
        btn.setTitle(chipSymbol(fx: fx, fy: fy), for: .normal)
        btn.titleLabel?.font   = .systemFont(ofSize: 15)
        btn.backgroundColor    = K.bgCard
        btn.layer.cornerRadius = 8
        btn.layer.borderWidth  = 1
        btn.layer.borderColor  = K.border.cgColor
        btn.clipsToBounds      = true
        btn.tag = Int(fx * 10) * 100 + Int(fy * 10)
        btn.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: K.chipH).isActive = true
        return btn
    }

    /// Maps a (frX, frY) preset to a descriptive Unicode symbol.
    private func chipSymbol(fx: CGFloat, fy: CGFloat) -> String {
        switch (fx, fy) {
        case (0,   0  ): return "↖"
        case (0.5, 0  ): return "↑"
        case (1,   0  ): return "↗"
        case (0,   0.5): return "←"
        case (0.5, 0.5): return "●"
        case (1,   0.5): return "→"
        case (0,   1  ): return "↙"
        case (0.5, 1  ): return "↓"
        case (1,   1  ): return "↘"
        default:          return "●"
        }
    }

    private func updateChipSelection() {
        for btn in chipButtons {
            let fx = CGFloat(btn.tag / 100) / 10.0
            let fy = CGFloat(btn.tag % 100) / 10.0
            let active = abs(fractionX - fx) < 0.09 && abs(fractionY - fy) < 0.09
            btn.backgroundColor  = active ? K.accent.withAlphaComponent(0.18) : K.bgCard
            btn.layer.borderColor = (active ? K.accent : K.border).cgColor
            btn.setTitleColor(active ? K.accent : K.textPrimary, for: .normal)
        }
    }

    // MARK: - Gesture
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let fw = frameBox.bounds.width
        let fh = K.frameHeight
        guard fw > 0, fh > 0 else { return }

        let pillW   = min(max(K.pillMinW, pillLabel.intrinsicContentSize.width + 20), fw - K.marginH * 2)
        let usableW = max(1, fw - pillW - K.marginH * 2)
        let usableH = max(1, fh - K.pillH - K.marginV * 2)

        switch g.state {
        case .began:
            dragStartFractionX = fractionX
            dragStartFractionY = fractionY

        case .changed:
            let t    = g.translation(in: frameBox)
            let newX = max(0, min(1, dragStartFractionX + t.x / usableW))
            let newY = max(0, min(1, dragStartFractionY + t.y / usableH))
            if newX != fractionX || newY != fractionY {
                fractionX = newX; fractionY = newY   // didSet triggers setNeedsLayout
                onFractionChanged?(fractionX, fractionY)
            }

        default: break
        }
    }

    @objc private func chipTapped(_ sender: UIButton) {
        let fx = CGFloat(sender.tag / 100) / 10.0
        let fy = CGFloat(sender.tag % 100) / 10.0
        fractionX = fx; fractionY = fy
        springToPill(animated: true)
        onFractionChanged?(fractionX, fractionY)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitleDragHandleView
// MARK: ══════════════════════════════════════════════════

/// A small pill that floats above the subtitle overlay while the player controls are visible.
/// The user can drag it in any direction to reposition the subtitle in 2D.
///
///  ┌────────────────────────┐
///  │  ⊹  Move subtitle      │   ← pill (blurred glass, accent border)
///  └────────────────────────┘
///
/// Callbacks:
///   onDragBegan  — fired once when the user touches down
///   onDrag(tx,ty) — cumulative translation in points from drag-start (fires every .changed)
///   onDragEnded  — fired when the gesture ends / cancels
///
/// The player is responsible for converting tx/ty to fraction deltas and updating constraints.
final class SubtitleDragHandleView: UIView {

    // MARK: - Callbacks
    var onDragBegan: (() -> Void)?
    var onDrag:      ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    // MARK: - Private UI
    private let blur  = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let label = UILabel()

    // MARK: - Init
    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        // The handle itself never intercepts taps meant for the player —
        // only its own UIPanGestureRecognizer does.
        isUserInteractionEnabled = true

        // ── Blurred pill background ────────────────────────────────
        blur.clipsToBounds      = true
        blur.layer.cornerRadius = 14
        blur.layer.borderWidth  = 1
        blur.layer.borderColor  = UIColor(hex: "#7B6FFF").withAlphaComponent(0.55).cgColor
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        // ── Arrow/move icon (SF Symbol) ────────────────────────────
        let cfg = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let img = UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right",
                          withConfiguration: cfg)
        let iv  = UIImageView(image: img)
        iv.tintColor              = UIColor(hex: "#7B6FFF")
        iv.contentMode            = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(iv)

        // ── "Move" label ───────────────────────────────────────────
        label.text      = "Move subtitle"
        label.font      = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = UIColor(hex: "#C8C0FF")
        label.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(label)

        // ── Constraints ────────────────────────────────────────────
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.heightAnchor.constraint(equalToConstant: 28),

            iv.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 10),
            iv.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 14),
            iv.heightAnchor.constraint(equalToConstant: 14),

            label.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
            label.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
            label.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -10),
        ])

        // ── Pan gesture ─────────────────────────────────────────────
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    // MARK: - Touch feedback
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        UIView.animate(withDuration: 0.10) { self.transform = CGAffineTransform(scaleX: 0.94, y: 0.94) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.4) {

            self.transform = .identity
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        UIView.animate(withDuration: 0.18) { self.transform = .identity }
    }

    // MARK: - Pan
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            onDragBegan?()
        case .changed:
            let t = g.translation(in: superview)
            onDrag?(t.x, t.y)
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.4) {

                self.transform = .identity
            }
            onDragEnded?()
        default: break
        }
    }
}


// MARK: - Timeline, seeking & stream reconnect
//
// Timeline: every frame (and every VLC time report) goes through `refreshTimeline()`,
// which reads the PlaybackClock, so the bar, both time labels and subtitles always
// agree and update the instant any seek happens (bar, swipe, ±10 s, double tap,
// resume prompt). `lastGoodMs` is the last position known to be real; it survives
// stream drops and is what resume and Jellyfin reporting use.
//
// Reconnect (network streams only): a VLC error, an "end" well before the real
// length, or 15 s without the time moving while not paused means the connection
// dropped. The player keeps the position, reopens the stream at it with a bigger
// cache, and backs off 1-2-4-8-15-30 s over 6 attempts. When the network itself is
// down it waits and retries the moment NWPathMonitor reports it back. After the
// last attempt it shows Retry / Close; the resume point is already saved.

extension VLCPlayerViewController {

    // MARK: Time

    /// Media length in ms; remembered so it stays known while a stream reconnects.
    var durationMs: Int64 {
        let d = Int64(mediaPlayer.media?.length.intValue ?? 0)
        if d > 0 { knownDurationMs = d }
        return knownDurationMs
    }

    /// What the timeline shows right now.
    var currentPlaybackMs: Int64 {
        isReconnecting ? lastGoodMs : clock.currentMs(at: CACurrentMediaTime())
    }

    /// 0…1 based on the last real position (not VLC's, which drops to 0 on a disconnect).
    private var progressFraction: Float {
        let dur = durationMs
        return dur > 0 ? Float(Double(lastGoodMs) / Double(dur)) : mediaPlayer.position
    }

    fileprivate func refreshTimeline() {
        guard !isSeeking else { return }
        let now   = CACurrentMediaTime()
        let vlcMs = mediaPlayer.time.intValue
        if vlcMs != lastVLCMsSeen { lastVLCMsSeen = vlcMs; lastVLCProgressAt = now }

        let dur = durationMs
        var ms: Int64
        if isReconnecting {
            ms = lastGoodMs                              // hold the timeline where it dropped
        } else {
            let playing = mediaPlayer.isPlaying
            clock.sync(vlcMs: Int64(max(vlcMs, 0)), playing: playing, rate: mediaPlayer.rate, at: now)
            ms = clock.currentMs(at: now)
            if dur > 0 { ms = min(ms, dur) }
            if playing && vlcMs > 0 && !clock.isSeekPending { lastGoodMs = ms }
        }

        seekBar.value    = dur > 0 ? Float(Double(ms) / Double(dur)) : mediaPlayer.position
        timeLabel.text   = formatTime(Int32(clamping: ms))
        remainLabel.text = "-" + formatTime(dur > 0 ? Int32(clamping: dur - ms)
                                                    : (mediaPlayer.remainingTime?.intValue ?? 0))
        subtitleOverlay.setText(subtitleEngine.subtitle(at: Int32(clamping: ms)))
    }

    /// The one way to seek: moves VLC and shows the new time immediately.
    func seekTo(ms target: Int64) {
        let dur = durationMs
        let t = dur > 0 ? min(max(0, target), max(0, dur - 1_000)) : max(0, target)
        clock.seek(to: t, at: CACurrentMediaTime())
        lastGoodMs = t
        mediaPlayer.time = VLCTime(int: Int32(clamping: t))
        refreshTimeline()
    }

    func seekTo(fraction: Float) {
        let dur = durationMs
        if dur > 0 { seekTo(ms: Int64(Double(fraction) * Double(dur))) }
        else { mediaPlayer.position = fraction }
    }

    /// Final report, once, from viewDidDisappear.
    fileprivate func reportSessionEnd() {
        guard !sessionEndReported else { return }
        sessionEndReported = true
        let dur = durationMs
        let finished = playedToEnd || (dur > 0 && Double(lastGoodMs) >= Double(dur) * 0.90)
        let ms = (finished && dur > 0) ? max(lastGoodMs, dur) : lastGoodMs
        onPlaybackSessionEnded?(ms, dur, finished)
    }

    // MARK: Reconnect

    fileprivate var canReconnect: Bool { autoReconnect && !mediaURL.isFileURL }

    /// `.ended` on a network stream more than 15 s before its length = dropped connection.
    fileprivate var shouldReconnectAfterEnd: Bool {
        guard canReconnect else { return false }
        if isReconnecting { return true }
        let dur = durationMs
        guard hasStartedPlaying, dur > 0 else { return false }
        return lastGoodMs < dur - 15_000
    }

    fileprivate func handleStreamFailure() {
        if isReconnecting { scheduleReconnect(after: reconnectBackoff) } else { beginReconnect() }
    }

    fileprivate func startReconnectSupport() {
        reconnectBanner.onRetry = { [weak self] in
            guard let self else { return }
            self.reconnectAttempt = 0
            self.isReconnecting = true
            self.performReconnect()
        }
        reconnectBanner.onClose = { [weak self] in self?.closeTapped() }
        guard canReconnect else { return }

        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.watchdogTick()
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self else { return }
                let cameBack = up && !self.networkAvailable
                self.networkAvailable = up
                guard self.isReconnecting, !self.isDismissing else { return }
                if cameBack {
                    self.reconnectAttempt = 0            // fresh attempts once the network is back
                    self.performReconnect()
                } else if !up {
                    self.reconnectTimer?.invalidate(); self.reconnectTimer = nil
                    self.reconnectBanner.show(in: self.view, text: "Waiting for network…", failed: false)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "rs.player.network"))
        pathMonitor = monitor
    }

    fileprivate func stopReconnectSupport() {
        watchdogTimer?.invalidate(); watchdogTimer = nil
        reconnectTimer?.invalidate(); reconnectTimer = nil
        pathMonitor?.cancel(); pathMonitor = nil
        isReconnecting = false
        reconnectBanner.hide()
    }

    /// Runs every second: catches a stream that is "playing" but frozen.
    private func watchdogTick() {
        guard canReconnect, hasStartedPlaying, !isDismissing, !isReconnecting, !isSeeking else { return }
        let now = CACurrentMediaTime()
        if stableSince > 0, now - stableSince > 30 { reconnectAttempt = 0; stableSince = 0 }

        // Bytes still arriving = a slow link that is buffering, not a dead one.
        // Reopening then would throw the buffer away and make it worse.
        let bytes = mediaPlayer.media?.statistics.readBytes ?? 0
        if bytes != lastReadBytes { lastReadBytes = bytes; lastBytesAt = now }

        let state = mediaPlayer.state
        let vlcMs = mediaPlayer.time.intValue
        if vlcMs != lastVLCMsSeen { lastVLCMsSeen = vlcMs; lastVLCProgressAt = now }
        checkAudioAlive(now: now, state: state)

        if vlcMs == lastVLCMsSeen && (state == .paused || state == .stopped || isShowingResumePrompt) {
            lastVLCProgressAt = now
            return
        }
        if now - lastVLCProgressAt > 15 && now - lastBytesAt > 15 { beginReconnect() }
    }

    /// Video playing but no audio buffers played for 3 s = the audio output died.
    /// Restart the audio track in place (no rebuffer); if that keeps happening
    /// (3 times in 30 s), reopen the stream at the current position.
    private func checkAudioAlive(now: CFTimeInterval, state: VLCMediaPlayerState) {
        let played = mediaPlayer.media?.statistics.playedAudioBuffers ?? 0
        let timeMoving = now - lastVLCProgressAt < 1.5
        let track = mediaPlayer.currentAudioTrackIndex
        guard state == .playing, timeMoving, track >= 0, !clock.isSeekPending else {
            lastAudioBuffers = played; audioSilentSince = 0
            return
        }
        if played != lastAudioBuffers {
            lastAudioBuffers = played; audioSilentSince = 0
            return
        }
        if audioSilentSince == 0 { audioSilentSince = now; return }
        guard now - audioSilentSince > 3 else { return }
        audioSilentSince = 0

        audioRecoveries = audioRecoveries.filter { now - $0 < 30 } + [now]
        if audioRecoveries.count >= 3 {
            audioRecoveries.removeAll()
            beginReconnect()
            return
        }
        mediaPlayer.currentAudioTrackIndex = -1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.mediaPlayer.currentAudioTrackIndex = track
        }
    }

    private func beginReconnect() {
        guard canReconnect, !isDismissing, !isReconnecting else { return }
        isReconnecting = true
        stableSince = 0
        stopDisplayLink()
        savePosition()                                   // keep the resume point (and tell Jellyfin)
        reconnectBanner.show(in: view,
                             text: networkAvailable ? "Connection lost · reconnecting…" : "Waiting for network…",
                             failed: false)
        scheduleReconnect(after: 0.5)
    }

    private var reconnectBackoff: TimeInterval {
        [1, 2, 4, 8, 15, 30][min(max(reconnectAttempt - 1, 0), 5)]
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        reconnectTimer?.invalidate(); reconnectTimer = nil
        guard isReconnecting, !isDismissing else { return }
        guard reconnectAttempt < maxReconnectAttempts else { reconnectGaveUp(); return }
        guard networkAvailable else {
            // The path monitor retries the moment the network comes back.
            reconnectBanner.show(in: view, text: "Waiting for network…", failed: false)
            return
        }
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.performReconnect()
        }
    }

    private func performReconnect() {
        reconnectTimer?.invalidate(); reconnectTimer = nil
        guard isReconnecting, !isDismissing else { return }
        reconnectAttempt += 1
        reconnectBanner.show(in: view, text: "Reconnecting… \(reconnectAttempt)/\(maxReconnectAttempts)", failed: false)

        let resumeMs = max(0, lastGoodMs - 2_000)          // replay 2 s for context
        reconnectResumeMs = resumeMs
        pendingSwitchStops += 1                            // our own stop must not close the player
        mediaPlayer.stop()
        let media = VLCMedia(url: mediaURL)
        mediaOptions.forEach { media.addOption($0) }
        media.addOption(":network-caching=\(min(3_000 + reconnectAttempt * 1_500, 12_000))")
        media.addOption(":http-reconnect")
        media.addOption(":start-time=\(String(format: "%.1f", Double(resumeMs) / 1000))")
        mediaPlayer.media = media
        hasAttemptedResume = true                          // no resume prompt on a reconnect
        clock.seek(to: resumeMs, at: CACurrentMediaTime())
        mediaPlayer.play()

        // Nothing playing within 12 s → next attempt.
        let attempt = reconnectAttempt
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            guard let self, self.isReconnecting, self.reconnectAttempt == attempt else { return }
            self.scheduleReconnect(after: self.reconnectBackoff)
        }
    }

    fileprivate func reconnectSucceeded() {
        isReconnecting = false
        reconnectTimer?.invalidate(); reconnectTimer = nil
        let now = CACurrentMediaTime()
        stableSince = now
        lastVLCProgressAt = now
        clock.seek(to: reconnectResumeMs, at: now)         // hold the timeline until VLC reports
        reconnectBanner.hide()
    }

    private func reconnectGaveUp() {
        reconnectTimer?.invalidate(); reconnectTimer = nil
        savePosition()
        reconnectBanner.show(in: view,
                             text: "Can't reach the server · saved at \(formatTime(Int32(clamping: lastGoodMs)))",
                             failed: true)
    }
}

