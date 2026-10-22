//
//  VideoActionPopup.swift
//  Custom long-press pop-up for a video cell — thumbnail + title/subtitle up
//  top, then Play / Select / Share / Delete (or any actions you pass in).
//
//  Drop-in alternative to UIContextMenuConfiguration. Trigger it from a
//  UILongPressGestureRecognizer on the collection view; see
//  `VideoActionPopupPresenter` at the bottom for the wiring.
//
//  Styled with the app's design system via `Palette` (VideoViewController.swift):
//  Accent Theme icons, the floating-capsule panel fill, rounded titles.
//

import UIKit

// MARK: - Action Model

struct VideoAction {
    enum Style {
        case normal
        case destructive
    }

    let title: String
    let systemImage: String
    let style: Style
    let handler: () -> Void

    init(title: String, systemImage: String, style: Style = .normal, handler: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.style = style
        self.handler = handler
    }
}

// MARK: - Row

private final class PopupRowControl: UIControl {
    var onTap: (() -> Void)?

    init(action: VideoAction, showsSeparator: Bool, height: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = true
        accessibilityLabel = action.title
        accessibilityTraits = .button

        let destructive = action.style == .destructive

        let titleLabel = UILabel()
        titleLabel.text = action.title
        titleLabel.font = .appRounded(size: 15, weight: .semibold)
        titleLabel.textColor = destructive ? Palette.danger : .white

        let icon = UIImageView(image: UIImage(systemName: action.systemImage))
        icon.tintColor = destructive ? Palette.danger : Palette.accent
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = .init(pointSize: 16, weight: .semibold)

        for v in [titleLabel, icon] {
            v.isUserInteractionEnabled = false
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: icon.leadingAnchor, constant: -8)
        ])

        if showsSeparator {
            let line = UIView()
            line.isUserInteractionEnabled = false
            line.backgroundColor = Palette.hairline
            line.translatesAutoresizingMaskIntoConstraints = false
            addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                line.trailingAnchor.constraint(equalTo: trailingAnchor),
                line.bottomAnchor.constraint(equalTo: bottomAnchor),
                line.heightAnchor.constraint(equalToConstant: 1)
            ])
        }

        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.08) : .clear }
    }
}

// MARK: - VideoActionPopupController

/// A small floating card, anchored near the long-pressed cell, dimmed
/// background behind it. Tap outside, swipe down, or pick an action to dismiss.
final class VideoActionPopupController: UIViewController {

    // MARK: Config

    private let thumbnail: UIImage?
    private let popupTitle: String
    private let subtitle: String?
    private let actions: [VideoAction]
    private let anchorFrame: CGRect
    private let anchorSnapshot: UIView?

    // MARK: UI

    private let dimmingView = UIView()
    private let card = UIView()
    private var cardTopConstraint: NSLayoutConstraint!
    private var cardCenterXConstraint: NSLayoutConstraint!
    private var didPositionCard = false
    private var isDismissing = false

    private enum Metrics {
        static let cardWidth: CGFloat = 264
        static let cornerRadius: CGFloat = 20
        static let rowHeight: CGFloat = 50
        static let headerHeight: CGFloat = 72
        static let edgeMargin: CGFloat = 12
    }

    private var cardHeight: CGFloat {
        Metrics.headerHeight + CGFloat(actions.count) * Metrics.rowHeight
    }

    // MARK: Init

    /// - Parameters:
    ///   - anchorFrame: the long-pressed cell's frame, in window coordinates.
    ///     The card sits just below (or above, if there isn't room) this rect.
    ///   - anchorSnapshot: optional snapshot of the cell, shown above the dim
    ///     so the pressed item stays visible ("lifted" look).
    init(thumbnail: UIImage?,
         title: String,
         subtitle: String?,
         actions: [VideoAction],
         anchorFrame: CGRect,
         anchorSnapshot: UIView? = nil) {
        self.thumbnail = thumbnail
        self.popupTitle = title
        self.subtitle = subtitle
        self.actions = actions
        self.anchorFrame = anchorFrame
        self.anchorSnapshot = anchorSnapshot
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupDimmingView()
        setupSnapshot()
        setupCard()
        populateCard()

        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissTapped))
        swipe.direction = .down
        view.addGestureRecognizer(swipe)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionCard()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        animateIn()
    }

    // MARK: Setup

    private func setupDimmingView() {
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        dimmingView.alpha = 0
        dimmingView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimmingView)
        NSLayoutConstraint.activate([
            dimmingView.topAnchor.constraint(equalTo: view.topAnchor),
            dimmingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmingView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        dimmingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissTapped)))
    }

    private func setupSnapshot() {
        guard let snap = anchorSnapshot else { return }
        snap.frame = anchorFrame
        snap.isUserInteractionEnabled = false
        snap.alpha = 0
        view.addSubview(snap)
    }

    private func setupCard() {
        card.backgroundColor = Palette.panel
        card.layer.cornerRadius = Metrics.cornerRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = Palette.cardStroke.cgColor
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        view.addSubview(card)

        cardTopConstraint = card.topAnchor.constraint(equalTo: view.topAnchor, constant: anchorFrame.maxY + 8)
        cardCenterXConstraint = card.centerXAnchor.constraint(equalTo: view.leadingAnchor, constant: anchorFrame.midX)
        NSLayoutConstraint.activate([
            cardTopConstraint,
            cardCenterXConstraint,
            card.widthAnchor.constraint(equalToConstant: Metrics.cardWidth)
        ])
    }

    private func populateCard() {
        let rows: [UIView] = actions.enumerated().map { index, action in
            let row = PopupRowControl(action: action,
                                      showsSeparator: index < actions.count - 1,
                                      height: Metrics.rowHeight)
            row.onTap = { [weak self] in self?.finish(with: action) }
            return row
        }

        let stack = UIStackView(arrangedSubviews: [makeHeader()] + rows)
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
    }

    private func makeHeader() -> UIView {
        let container = UIView()

        let imageView = UIImageView(image: thumbnail)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 10
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = Palette.card
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = popupTitle
        titleLabel.font = .appRounded(size: 15, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1

        let subtitleLabel = UILabel()
        subtitleLabel.text = subtitle
        subtitleLabel.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        subtitleLabel.textColor = Palette.secondaryText
        subtitleLabel.isHidden = subtitle == nil

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let hairline = UIView()
        hairline.backgroundColor = Palette.hairline
        hairline.translatesAutoresizingMaskIntoConstraints = false

        [imageView, textStack, hairline].forEach { container.addSubview($0) }

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: Metrics.headerHeight),

            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            imageView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 46),
            imageView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            textStack.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1)
        ])
        return container
    }

    // MARK: Positioning

    /// Runs once the view has its real size. Below the cell if it fits, else
    /// above, then clamped fully inside the safe area both ways.
    private func positionCard() {
        guard !didPositionCard, view.bounds.height > 0 else { return }
        didPositionCard = true

        let bounds = view.bounds
        let safe = view.safeAreaInsets
        let h = cardHeight

        let spaceBelow = bounds.height - safe.bottom - anchorFrame.maxY
        var top = spaceBelow >= h + 16 ? anchorFrame.maxY + 8 : anchorFrame.minY - h - 8
        top = min(max(top, safe.top + 8), bounds.height - safe.bottom - h - 8)
        cardTopConstraint.constant = top

        let half = Metrics.cardWidth / 2
        cardCenterXConstraint.constant = min(max(anchorFrame.midX, half + Metrics.edgeMargin),
                                             bounds.width - half - Metrics.edgeMargin)
    }

    // MARK: Animation

    private func animateIn() {
        UIView.animate(withDuration: 0.28, delay: 0,
                       usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4,
                       options: .curveEaseOut) {
            self.dimmingView.alpha = 1
            self.anchorSnapshot?.alpha = 1
            self.card.alpha = 1
            self.card.transform = .identity
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @objc private func dismissTapped() {
        animateOutAndDismiss(completion: nil)
    }

    private func finish(with action: VideoAction) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        animateOutAndDismiss { action.handler() }
    }

    private func animateOutAndDismiss(completion: (() -> Void)?) {
        guard !isDismissing else { return }
        isDismissing = true
        UIView.animate(withDuration: 0.14, delay: 0, options: .curveEaseIn, animations: {
            self.dimmingView.alpha = 0
            self.anchorSnapshot?.alpha = 0
            self.card.alpha = 0
            self.card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        }, completion: { _ in
            self.dismiss(animated: false, completion: completion)
        })
    }
}

// MARK: - VideoActionPopupPresenter

/// Wires a UILongPressGestureRecognizer onto a collection view and hands you
/// the index path so you can build the popup for that cell. Keep one instance
/// alive per collection view (e.g. a stored property on the view controller).
///
///     private lazy var actionPopupPresenter = VideoActionPopupPresenter(
///         collectionView: collectionView,
///         hostViewController: self
///     ) { [weak self] indexPath in
///         self?.presentActionPopup(for: indexPath)
///     }
///
///     // viewDidLoad: actionPopupPresenter.install()
///
///     // presentActionPopup: build VideoActionPopupController(..., anchorFrame:
///     // cell.convert(cell.bounds, to: nil), anchorSnapshot: cell.snapshotView(afterScreenUpdates: false))
///     // and `present(popup, animated: false)`.
///
/// Don't also install a UIContextMenuConfiguration — the two long-press
/// handlers would compete.
final class VideoActionPopupPresenter: NSObject, UIGestureRecognizerDelegate {
    private weak var collectionView: UICollectionView?
    private weak var hostViewController: UIViewController?
    private let onLongPress: (IndexPath) -> Void
    private var recognizer: UILongPressGestureRecognizer?

    init(collectionView: UICollectionView,
         hostViewController: UIViewController,
         onLongPress: @escaping (IndexPath) -> Void) {
        self.collectionView = collectionView
        self.hostViewController = hostViewController
        self.onLongPress = onLongPress
    }

    /// Call once, after the collection view exists (e.g. from viewDidLoad).
    func install() {
        guard let collectionView, recognizer == nil else { return }
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        gesture.minimumPressDuration = 0.4
        gesture.delegate = self
        collectionView.addGestureRecognizer(gesture)
        recognizer = gesture
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let collectionView else { return }
        let point = gesture.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point) else { return }
        onLongPress(indexPath)
    }
}
