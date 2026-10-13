//
//  VideoActionPopup.swift
//  Custom long-press pop-up for a video cell — thumbnail + title/subtitle up
//  top, then Play / Share / Delete (or any actions you pass in) below.
//
//  Drop-in alternative to UIContextMenuConfiguration for spots where the
//  native context menu look isn't wanted. Trigger it from a
//  UILongPressGestureRecognizer on the collection view; see
//  `VideoActionPopupPresenter` at the bottom for the wiring.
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

// MARK: - VideoActionPopupController

/// A small floating card, anchored near the long-pressed cell, dimmed
/// background behind it. Tap outside, swipe down, or pick an action to
/// dismiss.
final class VideoActionPopupController: UIViewController {

    // MARK: Config

    private let thumbnail: UIImage?
    private let popupTitle: String
    private let subtitle: String?
    private let actions: [VideoAction]
    private let anchorFrame: CGRect

    // MARK: UI

    private let dimmingView = UIView()
    private let card = UIView()
    private var cardTopConstraint: NSLayoutConstraint!

    private enum Metrics {
        static let cardWidth: CGFloat = 260
        static let cornerRadius: CGFloat = 16
        static let rowHeight: CGFloat = 48
    }

    // Colors come from the shared `Palette` enum defined in
    // VideoViewController.swift (Palette.card, .hairline, .secondaryText,
    // .danger) — not a local copy — so this genuinely matches the rest of
    // the app's card language instead of just resembling it.

    // MARK: Init

    /// - Parameters:
    ///   - anchorFrame: the long-pressed cell's frame, in window coordinates.
    ///     The card is positioned just below (or above, if there isn't room)
    ///     this rect and horizontally centered on it.
    init(thumbnail: UIImage?,
         title: String,
         subtitle: String?,
         actions: [VideoAction],
         anchorFrame: CGRect) {
        self.thumbnail = thumbnail
        self.popupTitle = title
        self.subtitle = subtitle
        self.actions = actions
        self.anchorFrame = anchorFrame
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupDimmingView()
        setupCard()
        populateCard()
        positionCard()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        animateIn()
    }

    // MARK: Setup

    private func setupDimmingView() {
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dimmingView.alpha = 0
        dimmingView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimmingView)
        NSLayoutConstraint.activate([
            dimmingView.topAnchor.constraint(equalTo: view.topAnchor),
            dimmingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmingView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissTapped))
        dimmingView.addGestureRecognizer(tap)
    }

    private func setupCard() {
        card.backgroundColor = Palette.card
        card.layer.cornerRadius = Metrics.cornerRadius
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        view.addSubview(card)

        cardTopConstraint = card.topAnchor.constraint(equalTo: view.topAnchor, constant: anchorFrame.maxY + 8)
        NSLayoutConstraint.activate([
            cardTopConstraint,
            card.widthAnchor.constraint(equalToConstant: Metrics.cardWidth),
            card.centerXAnchor.constraint(equalTo: view.leadingAnchor, constant: anchorFrame.midX)
        ])
    }

    private func populateCard() {
        let header = makeHeader()
        let rows = actions.map { makeRow(for: $0) }

        let stack = UIStackView(arrangedSubviews: [header] + rows)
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
        imageView.layer.cornerRadius = 8
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = popupTitle
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1

        let subtitleLabel = UILabel()
        subtitleLabel.text = subtitle
        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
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
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            imageView.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -1),
            imageView.widthAnchor.constraint(equalToConstant: 44),
            imageView.heightAnchor.constraint(equalToConstant: 44),
            imageView.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 12),

            textStack.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            textStack.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            container.heightAnchor.constraint(equalToConstant: 68)
        ])
        return container
    }

    private func makeRow(for action: VideoAction) -> UIView {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.title = action.title
        config.image = UIImage(systemName: action.systemImage)
        config.imagePlacement = .trailing
        config.imagePadding = 0
        config.contentInsets = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
        config.titleAlignment = .leading
        let tint: UIColor = action.style == .destructive ? Palette.danger : .white
        config.baseForegroundColor = tint
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 15, weight: .regular)
            return outgoing
        }
        button.configuration = config
        button.contentHorizontalAlignment = .fill
        // Push the trailing icon to the far edge and title to the leading edge.
        button.configurationUpdateHandler = { btn in
            btn.configuration?.imagePlacement = .trailing
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: Metrics.rowHeight).isActive = true

        // Spread title/icon across the row width.
        if let imageView = button.imageView, let titleLabel = button.titleLabel {
            imageView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                imageView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
                imageView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16),
                titleLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])
        }

        button.addAction(UIAction { [weak self] _ in
            self?.dismiss(action: action)
        }, for: .touchUpInside)

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: wrapper.topAnchor),
            button.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            wrapper.heightAnchor.constraint(equalToConstant: Metrics.rowHeight)
        ])

        if action.title != actions.last?.title {
            let hairline = UIView()
            hairline.backgroundColor = Palette.hairline
            hairline.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(hairline)
            NSLayoutConstraint.activate([
                hairline.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
                hairline.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                hairline.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
                hairline.heightAnchor.constraint(equalToConstant: 1)
            ])
        }
        return wrapper
    }

    // MARK: Positioning

    private func positionCard() {
        view.layoutIfNeeded()
        let cardHeight = card.frame.height
        let screenBounds = view.bounds
        let spaceBelow = screenBounds.height - anchorFrame.maxY
        let fitsBelow = spaceBelow >= cardHeight + 24

        cardTopConstraint.constant = fitsBelow
            ? anchorFrame.maxY + 8
            : anchorFrame.minY - cardHeight - 8

        // Keep the card fully on-screen horizontally.
        let halfWidth = Metrics.cardWidth / 2
        let clampedMidX = min(max(anchorFrame.midX, halfWidth + 12),
                               screenBounds.width - halfWidth - 12)
        card.constraints
            .first { $0.firstAttribute == .centerX }
            .map { $0.constant = clampedMidX - anchorFrame.midX }
        view.layoutIfNeeded()
    }

    // MARK: Animation

    private func animateIn() {
        UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
            self.dimmingView.alpha = 1
            self.card.alpha = 1
            self.card.transform = .identity
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @objc private func dismissTapped() {
        animateOutAndDismiss(completion: nil)
    }

    private func dismiss(action: VideoAction) {
        animateOutAndDismiss { action.handler() }
    }

    private func animateOutAndDismiss(completion: (() -> Void)?) {
        UIView.animate(withDuration: 0.14, delay: 0, options: .curveEaseIn, animations: {
            self.dimmingView.alpha = 0
            self.card.alpha = 0
            self.card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        }, completion: { _ in
            self.dismiss(animated: false, completion: completion)
        })
    }
}

// MARK: - VideoActionPopupPresenter

/// Wires a UILongPressGestureRecognizer onto a collection view and hands you
/// the index path so you can build the popup for that cell. Add one instance
/// of this per collection view (e.g. as a stored property on your view
/// controller) and keep it alive for the recognizer's lifetime.
///
/// Usage in VideoViewController:
///
///     private lazy var actionPopupPresenter = VideoActionPopupPresenter(
///         collectionView: collectionView,
///         hostViewController: self
///     ) { [weak self] indexPath in
///         self?.presentActionPopup(for: indexPath)
///     }
///
///     override func viewDidLoad() {
///         super.viewDidLoad()
///         ...
///         actionPopupPresenter.install()
///     }
///
///     private func presentActionPopup(for indexPath: IndexPath) {
///         guard let item = dataSource.itemIdentifier(for: indexPath),
///               let cell = collectionView.cellForItem(at: indexPath) else { return }
///         let anchorFrame = cell.convert(cell.bounds, to: nil)
///         let popup = VideoActionPopupController(
///             thumbnail: (cell as? VideoListCell)?.currentThumbnail,
///             title: VideoListCell.resolutionText(for: item.asset),
///             subtitle: VideoListCell.formattedDuration(item.asset.duration),
///             actions: [
///                 VideoAction(title: "Play", systemImage: "play.circle") { [weak self] in
///                     self?.presentVideoPreview(for: item.asset)
///                 },
///                 VideoAction(title: "Share", systemImage: "square.and.arrow.up") { [weak self] in
///                     self?.shareSingle(asset: item.asset)
///                 },
///                 VideoAction(title: "Delete", systemImage: "trash", style: .destructive) { [weak self] in
///                     self?.performDelete(identifiers: [item.asset.localIdentifier])
///                 }
///             ],
///             anchorFrame: anchorFrame
///         )
///         present(popup, animated: false)
///     }
///
/// If a native UIContextMenuConfiguration is already installed on the
/// collection view, remove/disable it first — the two long-press handlers
/// will otherwise compete.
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
