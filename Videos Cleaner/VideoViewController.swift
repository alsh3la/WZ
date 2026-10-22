//
//  VideoViewController.swift
//  Lists local videos from the Photos library with an enhanced UI:
//  grid/list toggle, search, filters, video preview, share, storage stats,
//  haptic feedback, and multi-select delete.
//

import UIKit
import Photos
import PhotosUI
import AVKit
import UniformTypeIdentifiers

// MARK: - Model

private struct VideoItem: Hashable {
    let asset: PHAsset
    var fileSize: Int64
    var duration: TimeInterval { asset.duration }

    /// True once we've tried to resolve a size and none of the asset's
    /// resources reported one (fileSize is left as -1 in that case).
    var isSizeUnknown: Bool { fileSize < 0 }
    /// Safe to sum — unresolved/unknown sizes contribute 0 rather than -1.
    var knownFileSize: Int64 { fileSize > 0 ? fileSize : 0 }

    static func == (lhs: VideoItem, rhs: VideoItem) -> Bool {
        lhs.asset.localIdentifier == rhs.asset.localIdentifier
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(asset.localIdentifier)
    }
}

// MARK: - Sort Order

private enum VideoSortOrder: String, CaseIterable {
    case dateNewest = "Newest First"
    case dateOldest = "Oldest First"
    case sizeLargest = "Largest First"
    case sizeSmallest = "Smallest First"
    case durationLongest = "Longest First"
    case durationShortest = "Shortest First"

    var icon: String {
        switch self {
        case .dateNewest:    return "calendar.badge.clock"
        case .dateOldest:    return "calendar.badge.minus"
        case .sizeLargest:   return "arrow.down.circle"
        case .sizeSmallest:  return "arrow.up.circle"
        case .durationLongest: return "clock.arrow.circlepath"
        case .durationShortest: return "timer"
        }
    }
}

// MARK: - Filter

private struct VideoFilter: Equatable {
    enum DurationBucket: String, CaseIterable {
        case all = "Any Duration"
        case short = "< 30s"
        case medium = "30s – 5m"
        case long = "> 5m"
    }
    enum SizeBucket: String, CaseIterable {
        case all = "Any Size"
        case small = "< 50 MB"
        case medium = "50 – 500 MB"
        case large = "> 500 MB"
    }
    var duration: DurationBucket = .all
    var size: SizeBucket = .all

    var isActive: Bool { duration != .all || size != .all }

    func matches(_ item: VideoItem) -> Bool {
        let dur = item.duration
        switch duration {
        case .all: break
        case .short:  if dur >= 30 { return false }
        case .medium: if dur < 30 || dur >= 300 { return false }
        case .long:   if dur < 300 { return false }
        }
        if size != .all && item.isSizeUnknown { return false }
        switch size {
        case .all: break
        case .small:  if item.fileSize >= 50 * 1_048_576 { return false }
        case .medium:
            if item.fileSize < 50 * 1_048_576 || item.fileSize >= 500 * 1_048_576 { return false }
        case .large:  if item.fileSize < 500 * 1_048_576 { return false }
        }
        return true
    }
}

// MARK: - View Mode

enum VideoViewMode: String, CaseIterable {
    case list = "List"
    case grid = "Grid"
    var icon: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

// MARK: - UIFont+Design

private extension UIFont {
    /// Returns this font with the given design (e.g. `.rounded`, `.monospaced`)
    /// applied, or nil if the system can't produce that variant.
    func withDesign(_ design: UIFontDescriptor.SystemDesign) -> UIFont? {
        guard let descriptor = fontDescriptor.withDesign(design) else { return nil }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

// MARK: - UIFont+Rounded

extension UIFont {
    /// Rounded system font — the app's "Display Titles / Item Titles" face.
    static func appRounded(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: d, size: size)
    }
}

// MARK: - Palette

/// UIKit bridge to the app's SwiftUI design system: AppHeaderTheme (background),
/// AccentTheme (accent / gradient — follows the theme picked in Settings) and
/// MenuDesignTokens (text, divider, destructive, badge colors).
enum Palette {
    typealias Badge = (background: UIColor, foreground: UIColor)

    private static var theme: AccentTheme { AccentThemeManager.shared.current }
    private static let tokens = DefaultMenuTokens()

    // Background — identical stops to AppHeaderTheme.backgroundGradient.
    static var backgroundGradient: [UIColor] { AppHeaderTheme.backgroundGradient.map { UIColor($0) } }
    static let background = UIColor.black
    static let card = UIColor.white.withAlphaComponent(0.05)          // tokens.groupBackground
    static let cardStroke = UIColor.white.withAlphaComponent(0.08)    // tokens.divider
    static let hairline = UIColor.white.withAlphaComponent(0.08)
    /// Floating capsule / popup surface (same fill as the tab bar and Watch menu).
    static let panel = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 0.98)
    static let groupedHeader = UIColor(red: 0.18, green: 0.18, blue: 0.20, alpha: 1)

    // Accent Theme
    static var accent: UIColor { UIColor(theme.accent) }
    static var accentSecondary: UIColor { UIColor(theme.fab) }
    static var cardSelected: UIColor { accent.withAlphaComponent(0.16) }
    static var signatureGradient: [UIColor] { [UIColor(theme.fab), UIColor(theme.accent)] }
    static var eyebrowGradient: [UIColor] { theme.gradient.map { UIColor($0) } }

    // Text / status
    static var danger: UIColor { UIColor(tokens.colors.destructive) }
    static var secondaryText: UIColor { UIColor(tokens.colors.textSecondary) }
    static var tertiaryText: UIColor { UIColor(tokens.colors.textEyebrow) }

    // Icon badges — tile + soft icon like the Library tiles; purple / amber from the Menu accents.
    static var badgeAccent: Badge { (UIColor(theme.tile), UIColor(theme.soft)) }
    static var badgePurpleSet: Badge {
        (UIColor(tokens.colors.accents.purple.background), UIColor(tokens.colors.accents.purple.foreground))
    }
    static var badgeAmberSet: Badge {
        (UIColor(tokens.colors.accents.amber.background), UIColor(tokens.colors.accents.amber.foreground))
    }
    // Legacy single-color names, kept so other files keep compiling.
    static var badgeTeal: UIColor { UIColor(theme.soft) }
    static var badgePurple: UIColor { UIColor(tokens.colors.accents.purple.foreground) }
    static var badgeOrange: UIColor { UIColor(tokens.colors.accents.amber.foreground) }

    /// Paints the accent signature gradient (top-leading to bottom-trailing)
    /// as a sublayer filling `view`'s bounds. Safe to call repeatedly from
    /// layoutSubviews — reuses the existing gradient layer if present.
    @discardableResult
    static func applySignatureGradient(to view: UIView, cornerRadius: CGFloat = 0) -> CAGradientLayer {
        let gradient = (view.layer.sublayers?.first as? CAGradientLayer) ?? CAGradientLayer()
        gradient.colors = signatureGradient.map(\.cgColor)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        gradient.cornerRadius = cornerRadius
        gradient.frame = view.bounds
        if gradient.superlayer == nil { view.layer.insertSublayer(gradient, at: 0) }
        return gradient
    }
}

// MARK: - Section Model

private enum Section: Hashable {
    case all
}

// MARK: - Summary Bar Layout

/// Shared constants for the floating selection summary bar, so its setup
/// constraints and its show/hide animation agree on the same numbers.
private enum SummaryBarLayout {
    /// Gap kept between the card and the safe area's bottom edge while visible.
    static let visibleMargin: CGFloat = 12
    /// Inset from the leading/trailing safe area edges.
    static let horizontalMargin: CGFloat = 16
    /// Bottom-constraint constant while hidden: pushes the card fully below
    /// the safe area (its own height, plus the visible-state gap, plus a
    /// buffer) so no sliver of it is ever visible mid-transition.
    static let hiddenOffset: CGFloat = SelectionSummaryBar.height + visibleMargin + 24
    /// Bottom-constraint constant while visible: pulls the card up off the
    /// safe area edge by the visible margin.
    static let visibleOffset: CGFloat = -visibleMargin
    /// Space to reserve at the bottom of the collection view's content while
    /// selecting, so the last row can scroll clear of the floating card.
    static let contentInsetWhileSelecting: CGFloat = SelectionSummaryBar.height + visibleMargin + 16
}

// MARK: - VideoViewController

final class VideoViewController: UIViewController {

    // MARK: Data

    private var allItems: [VideoItem] = []
    private var filteredItems: [VideoItem] = []
    private var fetchResult: PHFetchResult<PHAsset>?
    private var sortOrder: VideoSortOrder = .dateNewest
    private var filter = VideoFilter()
    private var viewMode: VideoViewMode =
        VideoViewMode(rawValue: UserDefaults.standard.string(forKey: "videos.viewMode") ?? "") ?? .list
    private var isLoadingSizes = false

    private var isSelecting = false { didSet { selectionStateDidChange() } }
    private var selectedIdentifiers: Set<String> = [] { didSet { updateSummaryBar() } }

    private var dataSource: UICollectionViewDiffableDataSource<Section, VideoItem>!
    private let imageManager: PHCachingImageManager = {
        let m = PHCachingImageManager()
        m.allowsCachingHighQualityImages = false   // thumbnails only
        return m
    }()
    /// id → current item. Diffable items compare by id only, so cells read the live
    /// value (fresh size / asset) from here when they're configured or reconfigured.
    private var itemLookup: [String: VideoItem] = [:]
    private var thumbnailContentMode: PHImageContentMode { viewMode == .grid ? .aspectFit : .aspectFill }
    /// One shared options object: PHCachingImageManager only serves prefetched images
    /// to requests whose size, content mode AND options match.
    private let thumbnailOptions: PHImageRequestOptions = {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.isNetworkAccessAllowed = true
        return o
    }()

    /// Grid cells are ~190pt wide, so they get a sharper request than the 64pt list thumbnail.
    private var thumbnailSize: CGSize {
        let side = (viewMode == .grid ? 300 : 160) * UIScreen.main.scale
        return CGSize(width: side, height: side)
    }

    // MARK: UI

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = false
        cv.register(VideoListCell.self, forCellWithReuseIdentifier: VideoListCell.reuseID)
        cv.register(VideoGridCell.self, forCellWithReuseIdentifier: VideoGridCell.reuseID)
        cv.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 100, right: 0)
        return cv
    }()

    private let headerView = VideoScreenHeaderView(eyebrow: "LIBRARY · VIDEOS", title: "Videos")
    private let statsHeader = VideoStatsHeaderView()

    private let wzemptyStateView = wzEmptyStateView()

    private let summaryBar = SelectionSummaryBar()
    private var summaryBarBottomConstraint: NSLayoutConstraint!

    private var selectBarButton: UIBarButtonItem!
    private var sortBarButton: UIBarButtonItem!
    private var viewModeBarButton: UIBarButtonItem!
    private var filterBarButton: UIBarButtonItem!

    private let refreshControl = UIRefreshControl()

    /// Same navy-to-black wash AppHeaderTheme paints behind Menu/Settings/Inbox,
    /// reimplemented in UIKit so this screen matches the rest of the app.
    private let backgroundGradientLayer = CAGradientLayer()
    private let backgroundImageView = UIImageView()

    /// The user's custom background image (set in Settings), same one
    /// AppHeaderTheme.backgroundView(image:) and MenuScreenBackground honor
    /// elsewhere in the app. Pass it in from whoever instantiates this
    /// screen; nil falls back to the plain gradient wash.
    /// Height of whatever the host draws over the bottom of this screen (MainAppView's
    /// floating tab bar — pass its `tabBarHeight`, like the SwiftUI tabs get). The
    /// selection bar and scroll insets sit above it instead of underneath.
    var bottomInset: CGFloat = 0 {
        didSet { if isViewLoaded { applyBottomInsets() } }
    }

    var customBackgroundImage: UIImage? {
        didSet { updateBackgroundImage() }
    }

    private var previewRequestToken: UUID?
    private var presentedPlayer: AVPlayer?

    private lazy var actionPopupPresenter = VideoActionPopupPresenter(
        collectionView: collectionView,
        hostViewController: self
    ) { [weak self] indexPath in
        self?.presentActionPopup(for: indexPath)
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = ""
        navigationItem.backButtonTitle = "Videos"
        view.backgroundColor = Palette.background
        setupBackground()
        setupNavigationBar()
        setupHeader()
        setupStatsHeader()
        setupCollectionView()
        setupEmptyState()
        setupSummaryBar()
        applyBottomInsets(layout: false)
        configureDataSource()
        actionPopupPresenter.install()
        requestAuthorizationAndLoad()
        // Keeps the list current without needing a manual pull-to-refresh —
        // new/removed/edited videos (recorded, imported, deleted elsewhere)
        // are picked up as soon as the Photos library reports them.
        PHPhotoLibrary.shared().register(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Pick up a new accent theme / background image changed in Settings.
        headerView.refreshColors()
        navigationController?.navigationBar.tintColor = Palette.accent
        updateBackgroundImage()
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    // MARK: Setup

    /// Paints the AppHeaderTheme navy-to-black gradient behind everything,
    /// with the user's custom background image (if any) layered over it and
    /// dimmed 45% for legibility — the same treatment MenuScreenBackground
    /// applies on other tabs.
    private func setupBackground() {
        backgroundGradientLayer.colors = Palette.backgroundGradient.map(\.cgColor)
        backgroundGradientLayer.locations = [0, 0.5, 1]
        view.layer.insertSublayer(backgroundGradientLayer, at: 0)

        backgroundImageView.contentMode = .scaleAspectFill
        backgroundImageView.clipsToBounds = true
        backgroundImageView.isHidden = true
        backgroundImageView.translatesAutoresizingMaskIntoConstraints = false
        let dimOverlay = UIView()
        dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dimOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(backgroundImageView, at: 1)
        backgroundImageView.addSubview(dimOverlay)
        NSLayoutConstraint.activate([
            backgroundImageView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dimOverlay.topAnchor.constraint(equalTo: backgroundImageView.topAnchor),
            dimOverlay.leadingAnchor.constraint(equalTo: backgroundImageView.leadingAnchor),
            dimOverlay.trailingAnchor.constraint(equalTo: backgroundImageView.trailingAnchor),
            dimOverlay.bottomAnchor.constraint(equalTo: backgroundImageView.bottomAnchor)
        ])
        updateBackgroundImage()
    }

    private func updateBackgroundImage() {
        // Falls back to the Settings background so this screen matches Menu / Settings.
        let image = customBackgroundImage ?? AppSettingsStore.shared.backgroundImage
        backgroundImageView.image = image
        backgroundImageView.isHidden = image == nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backgroundGradientLayer.frame = view.bounds
    }

    private func setupNavigationBar() {
        // The title lives in the in-content header (eyebrow + heavy rounded title,
        // same as Menu / Settings), so the bar stays transparent and only carries buttons.
        navigationController?.navigationBar.prefersLargeTitles = false
        navigationItem.largeTitleDisplayMode = .never

        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationController?.navigationBar.standardAppearance = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.compactAppearance = appearance
        navigationController?.navigationBar.tintColor = Palette.accent

        sortBarButton = UIBarButtonItem(
            image: UIImage(systemName: "arrow.up.arrow.down.circle"),
            menu: makeSortMenu()
        )
        viewModeBarButton = UIBarButtonItem(
            image: UIImage(systemName: viewMode.icon),
            style: .plain, target: self, action: #selector(toggleViewMode)
        )
        filterBarButton = UIBarButtonItem(
            image: UIImage(systemName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"),
            style: .plain, target: self, action: #selector(presentFilters)
        )
        selectBarButton = UIBarButtonItem(
            title: "Select", style: .plain, target: self, action: #selector(selectButtonTapped)
        )
        navigationItem.rightBarButtonItems = [selectBarButton, sortBarButton, viewModeBarButton, filterBarButton]
    }

    private func setupCollectionView() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.refreshControl = refreshControl
        // Selection state lives entirely in `selectedIdentifiers`, not in UIKit's
        // native selection tracking — every tap is deselected right after we
        // handle it (see didSelectItemAt), so multi-select tracking is unused.
        collectionView.allowsMultipleSelection = false
        refreshControl.tintColor = Palette.accent
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: statsHeader.bottomAnchor, constant: 12),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerView)
        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])
    }

    private func setupStatsHeader() {
        statsHeader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statsHeader)
        // Fixed, always-on position under the safe area — not a reveal-on-
        // scroll header. (The old single-card version was pinned with a
        // permanent `constant: -100` that nothing ever animated away from,
        // so it silently never appeared; this replaces that dead behavior
        // outright rather than trying to patch its reveal logic.)
        NSLayoutConstraint.activate([
            statsHeader.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 14),
            statsHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statsHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])
        statsHeader.onTap = { [weak self] in self?.presentStorageBreakdown() }
    }

    private func setupEmptyState() {
        view.addSubview(wzemptyStateView)
        wzemptyStateView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            wzemptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            wzemptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 40),
            wzemptyStateView.topAnchor.constraint(greaterThanOrEqualTo: statsHeader.bottomAnchor, constant: 24),
            wzemptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            wzemptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])
        wzemptyStateView.onAction = { [weak self] in self?.requestAuthorizationAndLoad() }
    }

    private func setupSummaryBar() {
        summaryBar.translatesAutoresizingMaskIntoConstraints = false
        summaryBar.isHidden = true
        summaryBar.alpha = 0
        summaryBar.onSelectAll = { [weak self] in self?.toggleSelectAll() }
        summaryBar.onDelete   = { [weak self] in self?.deleteSelectedTapped() }
        summaryBar.onShare    = { [weak self] in self?.shareSelectedTapped() }
        view.addSubview(summaryBar)
        // Floating, not edge-to-edge: inset from both sides and anchored to
        // the safe area (which already accounts for a host tab bar), so it
        // reads as a card sitting above the content rather than a bar that
        // could butt up against — or get tucked under — a tab bar below it.
        // Hidden state parks it just below the safe area, fully offscreen.
        summaryBarBottomConstraint = summaryBar.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: SummaryBarLayout.hiddenOffset)
        NSLayoutConstraint.activate([
            summaryBar.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: SummaryBarLayout.horizontalMargin),
            summaryBar.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -SummaryBarLayout.horizontalMargin),
            summaryBarBottomConstraint
        ])
    }

    // MARK: Layout

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, env in
            guard let self else { return nil }
            return self.viewMode == .list ? self.makeListSection(env: env) : VideoGridLayout.makeSection(env: env)
        }
    }

    private func makeListSection(env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        // The cell's own constraints (5pt top/bottom card margins around a
        // fixed 64pt-tall thumbnail, nothing pinning it taller) always settle
        // at exactly 74pt — never 88. Declaring it as `.estimated(88)` forced
        // UICollectionView to run a second, corrective self-sizing pass right
        // after the first layout, shifting every row up by 14pt shortly after
        // appearing. A tap landing during that window could resolve against
        // the row's pre-correction position while the collection view was
        // already treating it as the next indexPath up — the "tap video 2,
        // select video 1" bug — and the same shift briefly changed the
        // content's top offset, letting the large title bleed over the first
        // cell for a frame. Using the real, fixed height removes the
        // correction pass (and the instability) entirely.
        let rowHeight: CGFloat = 74
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight)))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(
            widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 2
        section.contentInsets = .init(top: 16, leading: 0, bottom: 8, trailing: 0)
        return section
    }

    // Grid section geometry lives in `VideoGridLayout.makeSection(env:)`
    // (VideoGridView.swift) — a standalone type with no dependency on this
    // controller, so its layout math can't be affected by anything here.

    // MARK: Diffable Data Source

    private func configureDataSource() {
        dataSource = .init(collectionView: collectionView) { [weak self] cv, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            if self.viewMode == .list {
                let cell = cv.dequeueReusableCell(withReuseIdentifier: VideoListCell.reuseID, for: indexPath) as! VideoListCell
                self.configureListCell(cell, item: item)
                return cell
            } else {
                let cell = cv.dequeueReusableCell(withReuseIdentifier: VideoGridCell.reuseID, for: indexPath) as! VideoGridCell
                self.configureGridCell(cell, item: item)
                return cell
            }
        }
    }

    private func configureListCell(_ cell: VideoListCell, item: VideoItem) {
        let item = itemLookup[item.asset.localIdentifier] ?? item
        cell.configure(with: item.asset, fileSize: item.fileSize, viewMode: .list)
        cell.setSelectingMode(isSelecting)
        cell.setSelected(selectedIdentifiers.contains(item.asset.localIdentifier), animated: false)
        requestThumbnail(for: item, cell: cell)
    }

    private func configureGridCell(_ cell: VideoGridCell, item: VideoItem) {
        let item = itemLookup[item.asset.localIdentifier] ?? item
        cell.configure(with: item.asset, fileSize: item.fileSize)
        cell.setSelectingMode(isSelecting)
        cell.setSelected(selectedIdentifiers.contains(item.asset.localIdentifier), animated: false)
        requestThumbnail(for: item, cell: cell)
    }

    private func requestThumbnail(for item: VideoItem, cell: UICollectionViewCell) {
        let assetID = item.asset.localIdentifier
        // Cancel whatever request this cell instance still had in flight from
        // whatever it was previously displaying — otherwise, when the cell is
        // recycled for a new row (very common in fast scrolling), the old
        // request can complete afterward and paint the wrong thumbnail over
        // the new item's, since nothing was stopping it.
        if let listCell = cell as? VideoListCell, let inFlight = listCell.thumbnailRequestID {
            imageManager.cancelImageRequest(inFlight)
        } else if let gridCell = cell as? VideoGridCell, let inFlight = gridCell.thumbnailRequestID {
            imageManager.cancelImageRequest(inFlight)
        }

        let opts = thumbnailOptions
        // Grid cells show the full video frame letterboxed (aspectFit) rather
        // than cropped to fill the square (aspectFill) — cropping to fill was
        // what made every grid thumbnail look zoomed in on a slice of the
        // frame instead of the whole shot. The list row's small thumbnail is
        // unaffected and keeps its aspectFill crop.
        let contentMode = thumbnailContentMode
        let requestID = imageManager.requestImage(
            for: item.asset, targetSize: thumbnailSize,
            contentMode: contentMode, options: opts
        ) { [weak cell] image, _ in
            guard let cell else { return }
            // Belt-and-suspenders: even a request we didn't explicitly cancel
            // (e.g. it was already past cancellation) shouldn't apply itself
            // if the cell has since moved on to a different asset.
            if let listCell = cell as? VideoListCell {
                guard listCell.currentAssetID == assetID else { return }
                listCell.setThumbnail(image)
            } else if let gridCell = cell as? VideoGridCell {
                guard gridCell.currentAssetID == assetID else { return }
                gridCell.setThumbnail(image)
            }
        }
        if let listCell = cell as? VideoListCell { listCell.thumbnailRequestID = requestID }
        else if let gridCell = cell as? VideoGridCell { gridCell.thumbnailRequestID = requestID }
    }

    // MARK: Snapshot

    private func applySnapshot(animated: Bool = true, reconfigure: Set<String> = []) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, VideoItem>()
        snapshot.appendSections([.all])
        snapshot.appendItems(filteredItems, toSection: .all)
        // Items compare by id, so a changed size / asset would otherwise leave the
        // visible cell (and its skeleton) untouched.
        if !reconfigure.isEmpty {
            snapshot.reconfigureItems(filteredItems.filter { reconfigure.contains($0.asset.localIdentifier) })
        }
        dataSource.apply(snapshot, animatingDifferences: animated)
        updateEmptyState()
        updateStorageStats()
    }

    // MARK: Sort Menu

    private func makeSortMenu() -> UIMenu {
        let actions = VideoSortOrder.allCases.map { order in
            UIAction(title: order.rawValue, image: UIImage(systemName: order.icon),
                     state: order == sortOrder ? .on : .off) { [weak self] _ in
                self?.applySort(order)
            }
        }
        return UIMenu(title: "Sort Videos By", children: actions)
    }

    // MARK: Authorization

    private func requestAuthorizationAndLoad() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            loadVideos()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] new in
                DispatchQueue.main.async {
                    if new == .authorized || new == .limited { self?.loadVideos() }
                    else { self?.showAccessDeniedState() }
                }
            }
        case .denied, .restricted:
            showAccessDeniedState()
        @unknown default:
            showAccessDeniedState()
        }
    }

    private func showAccessDeniedState() {
        wzemptyStateView.showDenied()
        selectBarButton.isEnabled = false
        sortBarButton.isEnabled = false
        filterBarButton.isEnabled = false
        viewModeBarButton.isEnabled = false
        collectionView.isHidden = true
    }

    // MARK: Loading

    private func loadVideos() {
        collectionView.isHidden = false
        wzemptyStateView.hide()
        let previousSizes = Dictionary(uniqueKeysWithValues: allItems.map { ($0.asset.localIdentifier, $0.fileSize) })
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .video, options: options)
        fetchResult = result
        var fetched: [VideoItem] = []
        fetched.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            // Carry over a size we already resolved so a pull-to-refresh doesn't
            // flash every row back to "Calculating size…" while we redo work
            // we'd already done.
            let knownSize = previousSizes[asset.localIdentifier] ?? 0
            fetched.append(VideoItem(asset: asset, fileSize: knownSize))
        }
        allItems = fetched
        rebuildFiltered()
        resolveFileSizes()
    }

    private func resolveFileSizes() {
        guard !isLoadingSizes else { return }
        // Nothing left to resolve.
        guard allItems.contains(where: { $0.fileSize == 0 }) else { return }
        isLoadingSizes = true
        // Snapshot here, on the main thread, rather than reading `self.allItems`
        // from inside the background block below. `allItems` can be reassigned
        // on the main thread at any time (pull-to-refresh, or the Photos change
        // observer firing mid-resolve) — concurrently reading and writing the
        // same Array from two threads is undefined behavior and an intermittent
        // crash risk. A value-type snapshot avoids that entirely.
        let itemsSnapshot = allItems
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var resolved: [String: Int64] = [:]
            for item in itemsSnapshot where item.fileSize == 0 {
                let resources = PHAssetResource.assetResources(for: item.asset)
                guard let r = resources.first(where: { $0.type == .video || $0.type == .fullSizeVideo })
                        ?? resources.first else { continue }
                // `value(forKey: "fileSize")` returns an Any-boxed NSNumber whose
                // underlying objc type isn't guaranteed, so a direct `as? CLong`
                // conditional cast can silently fail and leave the row stuck on
                // "Calculating size…" forever. Going through NSNumber directly
                // sidesteps that.
                if let number = r.value(forKey: "fileSize") as? NSNumber {
                    resolved[item.asset.localIdentifier] = number.int64Value
                }
            }
            DispatchQueue.main.async {
                self.isLoadingSizes = false
                var touched = Set<String>()
                // Only items that were part of this pass may become "unknown"; ones
                // inserted mid-resolve are still waiting for their own pass.
                let attempted = Set(itemsSnapshot.filter { $0.fileSize == 0 }.map { $0.asset.localIdentifier })
                for i in self.allItems.indices {
                    let id = self.allItems[i].asset.localIdentifier
                    if let s = resolved[id] {
                        self.allItems[i].fileSize = s
                        touched.insert(id)
                    } else if self.allItems[i].fileSize == 0, attempted.contains(id) {
                        // No resource reported a size at all (e.g. an iCloud
                        // asset not yet downloaded locally) — stop claiming
                        // we're still calculating it.
                        self.allItems[i].fileSize = -1
                        touched.insert(id)
                    }
                }
                self.rebuildFiltered(reconfigure: touched)
                self.resolveFileSizes()   // picks up anything inserted while this pass ran
            }
        }
    }

    // MARK: Filter + Sort + Search Pipeline

    private func rebuildFiltered(animated: Bool = false, reconfigure: Set<String> = []) {
        itemLookup = Dictionary(allItems.map { ($0.asset.localIdentifier, $0) }, uniquingKeysWith: { $1 })
        var items = allItems
        // Filter
        items = items.filter { filter.matches($0) }
        // Sort
        switch sortOrder {
        case .dateNewest:
            items.sort { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        case .dateOldest:
            items.sort { ($0.asset.creationDate ?? .distantPast) < ($1.asset.creationDate ?? .distantPast) }
        case .sizeLargest:   items.sort { $0.knownFileSize > $1.knownFileSize }
        case .sizeSmallest:  items.sort { $0.knownFileSize < $1.knownFileSize }
        case .durationLongest:  items.sort { $0.duration > $1.duration }
        case .durationShortest: items.sort { $0.duration < $1.duration }
        }
        filteredItems = items
        applySnapshot(animated: animated, reconfigure: reconfigure)
    }

    private func applySort(_ order: VideoSortOrder) {
        sortOrder = order
        sortBarButton.menu = makeSortMenu()
        rebuildFiltered(animated: true)
    }

    private func updateEmptyState() {
        if filteredItems.isEmpty {
            if allItems.isEmpty {
                wzemptyStateView.showNoVideos()
            } else {
                wzemptyStateView.showNoMatches()
            }
            collectionView.isHidden = true
        } else {
            wzemptyStateView.hide()
            collectionView.isHidden = false
        }
    }

    private func updateStorageStats() {
        let totalBytes = allItems.reduce(Int64(0)) { $0 + $1.knownFileSize }
        let totalDuration = allItems.reduce(0) { $0 + $1.duration }
        statsHeader.update(count: allItems.count, totalBytes: totalBytes, totalDuration: totalDuration)
    }

    // MARK: View Mode Toggle

    @objc private func toggleViewMode() {
        viewMode = viewMode == .list ? .grid : .list
        UserDefaults.standard.set(viewMode.rawValue, forKey: "videos.viewMode")
        imageManager.stopCachingImagesForAllAssets()   // cached size / content mode no longer match
        viewModeBarButton.image = UIImage(systemName: viewMode.icon)
        collectionView.collectionViewLayout.invalidateLayout()

        // `VideoItem` hashes/equates only on the asset's localIdentifier, so
        // switching list <-> grid produces an identical snapshot as far as the
        // diffable data source is concerned — it sees zero differences and
        // never re-dequeues cells with the new reuse identifier. The result is
        // stale VideoListCell/VideoGridCell instances left on screen, stretched
        // or squeezed into the new layout's frames (the overlapping/ghosted
        // thumbnails), and toggling back to List doesn't fix it either since
        // the same no-op diff happens again. Forcing a full reload guarantees
        // every visible cell is re-dequeued as the correct type for the mode
        // we just switched to.
        dataSource.applySnapshotUsingReloadData(dataSource.snapshot())

        Haptics.light()
    }

    // MARK: Filters

    @objc private func presentFilters() {
        let sheet = FilterSheetViewController(filter: filter)
        sheet.onApply = { [weak self] newFilter in
            self?.filter = newFilter
            self?.filterBarButton.image = UIImage(systemName:
                newFilter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            self?.rebuildFiltered(animated: true)
        }
        if let sheetVC = sheet.sheetPresentationController {
            sheetVC.detents = [.medium()]
            sheetVC.prefersGrabberVisible = true
            sheetVC.preferredCornerRadius = 24
        }
        present(sheet, animated: true)
    }

    private func presentStorageBreakdown() {
        let alert = UIAlertController(
            title: "Storage Breakdown",
            message: "You have \(allItems.count) videos stored locally.\n\nUse filters and sorting to find large or old videos you may want to delete.",
            preferredStyle: .actionSheet)
        alert.addAction(.init(title: "Close", style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = statsHeader
            pop.sourceRect = statsHeader.bounds
        }
        present(alert, animated: true)
    }

    // MARK: Selection Mode

    @objc private func selectButtonTapped() {
        isSelecting.toggle()
        Haptics.light()
    }

    private func selectionStateDidChange() {
        if isSelecting {
            selectBarButton.title = "Cancel"
            navigationItem.setRightBarButtonItems([selectBarButton], animated: true)
        } else {
            selectBarButton.title = "Select"
            selectedIdentifiers.removeAll()
            navigationItem.setRightBarButtonItems(
                [selectBarButton, sortBarButton, viewModeBarButton, filterBarButton], animated: true)
        }
        applyBottomInsets(layout: false)
        if isSelecting { summaryBar.isHidden = false }
        UIView.animate(withDuration: 0.28, delay: 0,
                       usingSpringWithDamping: 0.9, initialSpringVelocity: 0.4,
                       options: .curveEaseOut) {
            self.summaryBar.alpha = self.isSelecting ? 1 : 0
            self.view.layoutIfNeeded()
        } completion: { _ in
            if !self.isSelecting { self.summaryBar.isHidden = true }
        }
        applyBottomInsets(layout: false)
        for cell in collectionView.visibleCells {
            (cell as? SelectableVideoCell)?.setSelectingMode(isSelecting)
        }
    }

    /// Positions the selection bar and collection insets relative to `bottomInset`.
    private func applyBottomInsets(layout: Bool = true) {
        summaryBarBottomConstraint.constant = isSelecting
            ? SummaryBarLayout.visibleOffset - bottomInset
            : SummaryBarLayout.hiddenOffset
        let rest = bottomInset > 0 ? bottomInset + 16 : 100
        collectionView.contentInset.bottom = isSelecting
            ? bottomInset + SummaryBarLayout.contentInsetWhileSelecting
            : rest
        if layout { view.layoutIfNeeded() }
    }

    private func toggleSelectAll() {
        if selectedIdentifiers.count == filteredItems.count {
            selectedIdentifiers.removeAll()
        } else {
            selectedIdentifiers = Set(filteredItems.map { $0.asset.localIdentifier })
        }
        refreshSelectionBadges()
    }

    private func refreshSelectionBadges() {
        for cell in collectionView.visibleCells {
            guard let selectable = cell as? SelectableVideoCell,
                  let indexPath = collectionView.indexPath(for: cell),
                  let id = dataSource.itemIdentifier(for: indexPath)?.asset.localIdentifier else { continue }
            selectable.setSelected(selectedIdentifiers.contains(id), animated: true)
        }
    }

    private func updateSummaryBar() {
        let totalBytes = filteredItems
            .filter { selectedIdentifiers.contains($0.asset.localIdentifier) }
            .reduce(Int64(0)) { $0 + $1.knownFileSize }
        summaryBar.update(selectedCount: selectedIdentifiers.count,
                          totalBytes: totalBytes,
                          isAllSelected: !filteredItems.isEmpty && selectedIdentifiers.count == filteredItems.count)
    }

    // MARK: Refresh

    @objc private func handleRefresh() {
        loadVideos()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshControl.endRefreshing()
        }
    }

    // MARK: Deletion

    @objc private func deleteSelectedTapped() {
        guard !selectedIdentifiers.isEmpty else { return }
        let count = selectedIdentifiers.count
        let totalBytes = filteredItems
            .filter { selectedIdentifiers.contains($0.asset.localIdentifier) }
            .reduce(Int64(0)) { $0 + $1.knownFileSize }
        let sizeText = SelectionSummaryBar.byteFormatter.string(fromByteCount: totalBytes)

        let alert = UIAlertController(
            title: "Delete \(count) Video\(count == 1 ? "" : "s")?",
            message: "This will free up \(sizeText) and move the videos to Recently Deleted.",
            preferredStyle: .alert)
        alert.addAction(.init(title: "Cancel", style: .cancel))
        alert.addAction(.init(title: "Delete", style: .destructive) { [weak self] _ in
            self?.performDelete(identifiers: self?.selectedIdentifiers ?? [])
        })
        present(alert, animated: true)
    }

    private func performDelete(identifiers: Set<String>) {
        let assetsToDelete = allItems
            .filter { identifiers.contains($0.asset.localIdentifier) }
            .map { $0.asset }
        guard !assetsToDelete.isEmpty else { return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assetsToDelete as NSArray)
        }) { [weak self] success, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    self.allItems.removeAll { identifiers.contains($0.asset.localIdentifier) }
                    self.selectedIdentifiers.subtract(identifiers)
                    self.isSelecting = false
                    self.rebuildFiltered(animated: true)
                    Haptics.success()
                } else if let error {
                    self.showError(error)
                }
            }
        }
    }

    // MARK: Share

    @objc private func shareSelectedTapped() {
        guard !selectedIdentifiers.isEmpty else { return }
        let assets = allItems.filter { selectedIdentifiers.contains($0.asset.localIdentifier) }.map { $0.asset }
        // PHImageManager's completion handlers can fire concurrently on
        // different threads, so appending to a plain `[URL]` from each one
        // (the previous approach) was an unsynchronized concurrent-write race
        // — undefined behavior that could crash or silently drop entries.
        // An index-addressed array plus a lock avoids that and keeps results
        // in the original selection order regardless of completion timing.
        var urls = [URL?](repeating: nil, count: assets.count)
        let lock = NSLock()
        let group = DispatchGroup()
        for (index, asset) in assets.enumerated() {
            group.enter()
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { avAsset, _, _ in
                if let urlAsset = avAsset as? AVURLAsset {
                    lock.lock()
                    urls[index] = urlAsset.url
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: urls.compactMap { $0 }, applicationActivities: nil)
            if let pop = activity.popoverPresentationController {
                pop.sourceView = self.summaryBar
                pop.sourceRect = self.summaryBar.bounds
            }
            self.present(activity, animated: true)
        }
    }

    // MARK: Video Preview

    private func presentVideoPreview(for asset: PHAsset) {
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        // Guard against overlapping requests: if the user taps a second video
        // before the first one's PHImageManager fetch or player teardown has
        // finished, only the most recent tap should ever end up on screen.
        let requestToken = UUID()
        previewRequestToken = requestToken
        PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { [weak self] avAsset, _, _ in
            DispatchQueue.main.async {
                guard let self, let avAsset, self.previewRequestToken == requestToken else { return }
                self.showPlayer(for: avAsset)
            }
        }
    }

    private func showPlayer(for avAsset: AVAsset) {
        let present = { [weak self] in
            guard let self else { return }
            let player = AVPlayer(url: (avAsset as? AVURLAsset)?.url ?? URL(fileURLWithPath: ""))
            let controller = AVPlayerViewController()
            controller.player = player
            self.presentedPlayer = player
            self.present(controller, animated: true) { player.play() }
        }
        // `present()` is silently ignored by UIKit if this view controller
        // already has something presented — which is exactly what caused the
        // "plays the previous video again" symptom: tapping a second video
        // while the first video's player was still up (including mid-dismiss,
        // e.g. after a swipe-to-dismiss whose completion hadn't fired yet)
        // meant the new present() call did nothing, leaving the old player on
        // screen. Explicitly dismissing first — and pausing the outgoing
        // player so it doesn't keep playing in the background — guarantees
        // every tap actually gets its own fresh player.
        presentedPlayer?.pause()
        presentedPlayer = nil
        if let presented = presentedViewController {
            presented.dismiss(animated: false, completion: present)
        } else {
            present()
        }
    }

    private func showError(_ error: Error) {
        let alert = UIAlertController(
            title: "Couldn't Complete",
            message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(.init(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - UICollectionViewDelegate

// MARK: - PHPhotoLibraryChangeObserver

extension VideoViewController: PHPhotoLibraryChangeObserver {
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        // Delivered on an arbitrary background queue — hop to main before
        // touching any UI-owned or view-controller state.
        DispatchQueue.main.async { [weak self] in
            guard let self, let fetchResult = self.fetchResult,
                  let details = changeInstance.changeDetails(for: fetchResult) else { return }
            self.fetchResult = details.fetchResultAfterChanges
            self.applyLibraryChanges(details)
        }
    }
}

// MARK: - Incremental library updates

extension VideoViewController {
    /// Applies only what Photos reports as removed / inserted / changed instead of
    /// refetching and rebuilding every item. Known sizes are kept; only new or
    /// re-encoded assets are re-measured. Falls back to a full reload when Photos
    /// can't describe the change incrementally.
    fileprivate func applyLibraryChanges(_ details: PHFetchResultChangeDetails<PHAsset>) {
        guard details.hasIncrementalChanges else { loadVideos(); return }

        let removedIDs = Set(details.removedObjects.map(\.localIdentifier))
        let inserted = details.insertedObjects
        let changed = details.changedObjects
        guard !removedIDs.isEmpty || !inserted.isEmpty || !changed.isEmpty else { return }

        var touched = Set<String>()

        if !removedIDs.isEmpty {
            allItems.removeAll { removedIDs.contains($0.asset.localIdentifier) }
            selectedIdentifiers.subtract(removedIDs)
        }

        var indexByID = Dictionary(allItems.enumerated().map { ($1.asset.localIdentifier, $0) },
                                   uniquingKeysWith: { $1 })

        for asset in changed {
            guard let i = indexByID[asset.localIdentifier] else { continue }
            let old = allItems[i].asset
            // Metadata-only edits (favorite, caption) keep the measured size;
            // a different duration / resolution means the file was re-encoded.
            let sameFile = old.duration == asset.duration
                && old.pixelWidth == asset.pixelWidth
                && old.pixelHeight == asset.pixelHeight
            allItems[i] = VideoItem(asset: asset, fileSize: sameFile ? allItems[i].fileSize : 0)
            touched.insert(asset.localIdentifier)
        }

        for asset in inserted where indexByID[asset.localIdentifier] == nil {
            allItems.append(VideoItem(asset: asset, fileSize: 0))
            indexByID[asset.localIdentifier] = allItems.count - 1
        }

        rebuildFiltered(animated: true, reconfigure: touched)
        updateSummaryBar()
        resolveFileSizes()
    }
}

// MARK: - Prefetching

extension VideoViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ cv: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let assets = indexPaths.compactMap { dataSource.itemIdentifier(for: $0)?.asset }
        guard !assets.isEmpty else { return }
        imageManager.startCachingImages(for: assets, targetSize: thumbnailSize,
                                        contentMode: thumbnailContentMode, options: thumbnailOptions)
    }

    func collectionView(_ cv: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        let assets = indexPaths.compactMap { dataSource.itemIdentifier(for: $0)?.asset }
        guard !assets.isEmpty else { return }
        imageManager.stopCachingImages(for: assets, targetSize: thumbnailSize,
                                       contentMode: thumbnailContentMode, options: thumbnailOptions)
    }
}

extension VideoViewController: UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // Resolve via the data source's live snapshot, not `filteredItems` —
        // see the note on `toggleSelection(at:in:)` below.
        guard let tapped = dataSource.itemIdentifier(for: indexPath) else { return }
        guard isSelecting else {
            presentVideoPreview(for: tapped.asset)
            return
        }
        toggleSelection(at: indexPath, item: tapped, in: cv)
        // `selectedIdentifiers` is the single source of truth for what's selected —
        // UIKit's own native selection tracking is never consulted. Immediately
        // clearing it here stops that native state from accumulating and drifting
        // out of sync with ours (which used to happen across snapshot reloads —
        // filtering, sorting, size resolution, view-mode toggles — since those can
        // re-dequeue cells and reset UIKit's per-indexPath selection independently
        // of our set). Without this, a later tap on the same cell could get routed
        // to didDeselectItemAt when we expected didSelectItemAt (or vice versa),
        // which is why selection sometimes silently failed or toggled backwards.
        // Every tap now always arrives here, so behavior is consistent.
        cv.deselectItem(at: indexPath, animated: false)
    }

    func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let c = cell as? VideoListCell, let id = c.thumbnailRequestID {
            imageManager.cancelImageRequest(id); c.thumbnailRequestID = nil
        } else if let c = cell as? VideoGridCell, let id = c.thumbnailRequestID {
            imageManager.cancelImageRequest(id); c.thumbnailRequestID = nil
        }
    }

    private func toggleSelection(at indexPath: IndexPath, item: VideoItem, in cv: UICollectionView) {
        let identifier = item.asset.localIdentifier
        if selectedIdentifiers.contains(identifier) {
            selectedIdentifiers.remove(identifier)
        } else {
            selectedIdentifiers.insert(identifier)
            Haptics.light()
        }
        (cv.cellForItem(at: indexPath) as? SelectableVideoCell)?
            .setSelected(selectedIdentifiers.contains(identifier), animated: true)
    }

    // Long-press now opens `VideoActionPopupController` (see
    // `actionPopupPresenter` / `presentActionPopup(for:)`) instead of the
    // native context menu, so the card language matches the rest of the
    // screen's redesigned UI. UIContextMenuConfiguration and a custom
    // long-press recognizer would otherwise both fire off the same
    // gesture, so this collection view no longer implements the
    // contextMenuConfigurationForItemAt: family of delegate methods.

    private func presentActionPopup(for indexPath: IndexPath) {
        // Long-press during multi-select would fight with tap-to-toggle —
        // leave selection mode's own gesture handling alone here.
        guard !isSelecting,
              let item = dataSource.itemIdentifier(for: indexPath),
              let cell = collectionView.cellForItem(at: indexPath) else { return }

        let thumbnail = (cell as? VideoListCell)?.currentThumbnail ?? (cell as? VideoGridCell)?.currentThumbnail
        let anchorFrame = cell.convert(cell.bounds, to: nil)
        let asset = item.asset

        let resolution = (asset.pixelWidth > 0 && asset.pixelHeight > 0)
            ? "\(asset.pixelWidth) × \(asset.pixelHeight)" : "Video"
        let totalSeconds = Int(asset.duration.rounded())
        let duration = String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)

        let snapshot = cell.snapshotView(afterScreenUpdates: false)

        let popup = VideoActionPopupController(
            thumbnail: thumbnail,
            title: resolution,
            subtitle: duration,
            actions: [
                VideoAction(title: "Play", systemImage: "play.circle") { [weak self] in
                    self?.presentVideoPreview(for: asset)
                },
                VideoAction(title: "Select", systemImage: "checkmark.circle") { [weak self] in
                    guard let self else { return }
                    self.isSelecting = true
                    self.selectedIdentifiers.insert(asset.localIdentifier)
                    self.refreshSelectionBadges()
                },
                VideoAction(title: "Share", systemImage: "square.and.arrow.up") { [weak self] in
                    self?.shareSingle(asset: asset)
                },
                VideoAction(title: "Delete", systemImage: "trash", style: .destructive) { [weak self] in
                    self?.performDelete(identifiers: [asset.localIdentifier])
                }
            ],
            anchorFrame: anchorFrame,
            anchorSnapshot: snapshot
        )
        present(popup, animated: false)
    }

    private func shareSingle(asset: PHAsset) {
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { [weak self] avAsset, _, _ in
            DispatchQueue.main.async {
                guard let self, let urlAsset = avAsset as? AVURLAsset else { return }
                let activity = UIActivityViewController(activityItems: [urlAsset.url], applicationActivities: nil)
                if let pop = activity.popoverPresentationController {
                    pop.sourceView = self.view
                    pop.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
                }
                self.present(activity, animated: true)
            }
        }
    }
}

// MARK: - SelectableVideoCell Protocol

protocol SelectableVideoCell: AnyObject {
    func setSelectingMode(_ selecting: Bool)
    func setSelected(_ selected: Bool, animated: Bool)
    func setThumbnail(_ image: UIImage?)
}

// MARK: - VideoListCell

private final class VideoListCell: UICollectionViewCell, SelectableVideoCell {
    static let reuseID = "VideoListCell"

    private var isSelectingMode = false
    fileprivate var currentAssetID: String?
    fileprivate var thumbnailRequestID: PHImageRequestID?
    private let cardView = UIView()
    private let thumbnailView = UIImageView()
    private let durationLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let checkmarkBadge = UIImageView()
    private var thumbnailLeadingConstraint: NSLayoutConstraint!
    private let sizeShimmer = VideoShimmerView()
    private let thumbShimmer = VideoShimmerView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // Glassmorphism card: translucent fill + hairline stroke, 18pt radius
        // (radiusM) per the Pro Utility "Medium Cards/Rows" spec.
        cardView.backgroundColor = Palette.card
        cardView.layer.cornerRadius = 18
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 1
        cardView.layer.borderColor = Palette.cardStroke.cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.contentMode = .scaleAspectFill
        thumbnailView.clipsToBounds = true
        thumbnailView.layer.cornerRadius = 12
        thumbnailView.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        // Status/data chip: monospaced, matches the theme's "Data & Metrics" font.
        durationLabel.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        durationLabel.textColor = .white
        durationLabel.textAlignment = .center
        durationLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        durationLabel.layer.cornerRadius = 4
        durationLabel.clipsToBounds = true
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        // Item title: rounded bold ("Item Titles" spec).
        titleLabel.font = .systemFont(ofSize: 17, weight: .bold).withDesign(.rounded)
            ?? .boldSystemFont(ofSize: 17)
        titleLabel.textColor = .white

        // File size/status text is a data point → monospaced, secondary tone.
        subtitleLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        subtitleLabel.textColor = Palette.secondaryText

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        checkmarkBadge.contentMode = .scaleAspectFit
        checkmarkBadge.tintColor = Palette.accent
        checkmarkBadge.backgroundColor = Palette.background
        checkmarkBadge.layer.cornerRadius = 11
        checkmarkBadge.clipsToBounds = true
        checkmarkBadge.alpha = 0
        checkmarkBadge.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(cardView)
        cardView.addSubview(thumbnailView)
        thumbnailView.addSubview(durationLabel)
        cardView.addSubview(textStack)
        cardView.addSubview(checkmarkBadge)

        thumbnailView.insertSubview(thumbShimmer, at: 0)
        cardView.addSubview(sizeShimmer)
        thumbnailLeadingConstraint = thumbnailView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            thumbnailLeadingConstraint,
            thumbnailView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 64),
            thumbnailView.heightAnchor.constraint(equalToConstant: 64),

            durationLabel.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: -4),
            durationLabel.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -4),
            durationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),
            durationLabel.heightAnchor.constraint(equalToConstant: 15),

            textStack.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),

            checkmarkBadge.centerXAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            checkmarkBadge.topAnchor.constraint(equalTo: thumbnailView.topAnchor),
            checkmarkBadge.widthAnchor.constraint(equalToConstant: 22),
            checkmarkBadge.heightAnchor.constraint(equalToConstant: 22)
        ])
        NSLayoutConstraint.activate([
            thumbShimmer.topAnchor.constraint(equalTo: thumbnailView.topAnchor),
            thumbShimmer.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            thumbShimmer.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            thumbShimmer.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor),

            sizeShimmer.leadingAnchor.constraint(equalTo: subtitleLabel.leadingAnchor),
            sizeShimmer.centerYAnchor.constraint(equalTo: subtitleLabel.centerYAnchor),
            sizeShimmer.widthAnchor.constraint(equalToConstant: 84),
            sizeShimmer.heightAnchor.constraint(equalToConstant: 12)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailView.image = nil
        checkmarkBadge.alpha = 0
        setCardSelected(false)
        currentAssetID = nil
    }

    func configure(with asset: PHAsset, fileSize: Int64, viewMode: VideoViewMode) {
        currentAssetID = asset.localIdentifier
        titleLabel.text = VideoListCell.resolutionText(for: asset)
        if fileSize > 0 {
            subtitleLabel.text = VideoListCell.byteFormatter.string(fromByteCount: fileSize)
        } else if fileSize < 0 {
            subtitleLabel.text = "Unknown size"
        } else {
            subtitleLabel.text = " "   // keeps the line height; the skeleton bar covers it
        }
        sizeShimmer.setActive(fileSize == 0)
        thumbShimmer.setActive(thumbnailView.image == nil)
        durationLabel.text = " \(VideoListCell.formattedDuration(asset.duration)) "
    }

    func setThumbnail(_ image: UIImage?) {
        thumbnailView.image = image
        thumbShimmer.setActive(image == nil)
    }
    var currentThumbnail: UIImage? { thumbnailView.image }

    func setSelectingMode(_ selecting: Bool) {
        isSelectingMode = selecting
        thumbnailLeadingConstraint.constant = selecting ? 30 : 14
        UIView.animate(withDuration: 0.22) {
            self.checkmarkBadge.alpha = selecting ? 1 : 0
            self.contentView.layoutIfNeeded()
        }
        if !selecting { setCardSelected(false) }
    }

    func setSelected(_ selected: Bool, animated: Bool) {
        let apply = { self.setCardSelected(selected) }
        if animated { UIView.animate(withDuration: 0.15, animations: apply) }
        else { apply() }
    }

    private func setCardSelected(_ selected: Bool) {
        let symbol = selected ? "checkmark.circle.fill" : "circle"
        checkmarkBadge.image = UIImage(systemName: symbol)
        // (A gradient sublayer would paint *over* the symbol, so the filled look is
        // an accent glyph on a white disc instead.)
        checkmarkBadge.tintColor = selected ? Palette.accent : UIColor.white.withAlphaComponent(0.5)
        checkmarkBadge.backgroundColor = selected ? .white : Palette.background
        cardView.backgroundColor = selected ? Palette.cardSelected : Palette.card
        cardView.layer.borderColor = (selected ? Palette.accent : Palette.cardStroke).cgColor
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useGB, .useKB]; f.countStyle = .file; return f
    }()
    private static func formattedDuration(_ seconds: TimeInterval) -> String {
        let t = Int(seconds.rounded()); return String(format: "%d:%02d", t / 60, t % 60)
    }
    private static func resolutionText(for asset: PHAsset) -> String {
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return "Video" }
        return "\(asset.pixelWidth) × \(asset.pixelHeight)"
    }
}

// MARK: - VideoScreenHeaderView

/// Text filled with a horizontal gradient (the app's eyebrow treatment).
private final class GradientTextLabel: UIView {
    private let label = UILabel()
    private let gradient = CAGradientLayer()

    var attributedText: NSAttributedString? {
        didSet { label.attributedText = attributedText; invalidateIntrinsicContentSize() }
    }
    var colors: [UIColor] = [] {
        didSet { gradient.colors = colors.map(\.cgColor) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(gradient)
        gradient.mask = label.layer
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { label.intrinsicContentSize }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
        label.frame = bounds
    }
}

/// "Eyebrow + heavy rounded title" header — UIKit twin of AppHeaderTheme's
/// eyebrowText / largeTitleFont used on Menu, Settings and Inbox.
private final class VideoScreenHeaderView: UIView {
    private let eyebrowLabel = GradientTextLabel()
    private let titleLabel = UILabel()

    init(eyebrow: String, title: String) {
        super.init(frame: .zero)
        eyebrowLabel.attributedText = NSAttributedString(string: eyebrow, attributes: [
            .font: UIFont.appRounded(size: 13, weight: .bold),
            .kern: 2.5,
            .foregroundColor: UIColor.white
        ])
        titleLabel.text = title
        titleLabel.font = .appRounded(size: 42, weight: .heavy)
        titleLabel.textColor = .white
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.6

        let stack = UIStackView(arrangedSubviews: [eyebrowLabel, titleLabel])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
        refreshColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    func refreshColors() { eyebrowLabel.colors = Palette.eyebrowGradient }
}

// MARK: - VideoStatsHeaderView

/// Three stat cards — count / storage / total duration — replacing the old
/// single progress-bar card with the icon-badge card language (colored
/// rounded-square badge, big bold value, small uppercase caption).
private final class VideoStatsHeaderView: UIView {
    private let countCard = StatCard(icon: "film.fill", colors: Palette.badgeAccent)
    private let storageCard = StatCard(icon: "internaldrive.fill", colors: Palette.badgePurpleSet)
    private let durationCard = StatCard(icon: "clock.fill", colors: Palette.badgeAmberSet)

    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [countCard, storageCard, durationCard])
        stack.axis = .horizontal
        stack.spacing = 10
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onTap?() }

    func update(count: Int, totalBytes: Int64, totalDuration: TimeInterval) {
        countCard.setValue("\(count)", caption: "VIDEOS")
        storageCard.setValue(Self.byteFormatter.string(fromByteCount: totalBytes), caption: "STORAGE")
        durationCard.setValue(Self.durationText(totalDuration), caption: "DURATION")
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useGB]; f.countStyle = .file; return f
    }()

    private static func durationText(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(seconds / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }
}

// MARK: - StatCard

/// A single icon-badge stat card, reused three times above: a colored
/// rounded-square icon badge, a big bold value, and a small uppercase
/// letter-spaced caption underneath.
private final class StatCard: UIView {
    private let badge = UIView()
    private let iconView = UIImageView()
    private let valueLabel = UILabel()
    private let captionLabel = UILabel()

    init(icon: String, colors: Palette.Badge) {
        super.init(frame: .zero)
        backgroundColor = Palette.card
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Palette.cardStroke.cgColor
        translatesAutoresizingMaskIntoConstraints = false

        badge.backgroundColor = colors.background
        badge.layer.cornerRadius = 10
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = UIImage(systemName: icon)
        iconView.tintColor = colors.foreground
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(iconView)

        // "Data & Metrics" spec: monospaced bold for the big value.
        valueLabel.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
        valueLabel.textColor = .white
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.7
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        // "Status Labels" spec: monospaced bold, letter-spaced caption.
        captionLabel.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        captionLabel.textColor = Palette.tertiaryText
        captionLabel.translatesAutoresizingMaskIntoConstraints = false

        [badge, valueLabel, captionLabel].forEach { addSubview($0) }

        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            badge.widthAnchor.constraint(equalToConstant: 34),
            badge.heightAnchor.constraint(equalToConstant: 34),

            iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            valueLabel.topAnchor.constraint(equalTo: badge.bottomAnchor, constant: 10),
            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),

            captionLabel.topAnchor.constraint(equalTo: valueLabel.bottomAnchor, constant: 2),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            captionLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setValue(_ value: String, caption: String) {
        valueLabel.text = value
        captionLabel.attributedText = NSAttributedString(string: caption, attributes: [.kern: 1.0])
    }
}

// MARK: - EmptyStateView

private final class wzEmptyStateView: UIView {
    private let iconCircle = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let actionButton = UIButton(type: .system)

    var onAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        iconCircle.backgroundColor = Palette.card
        iconCircle.layer.cornerRadius = 44
        iconCircle.layer.borderWidth = 1
        iconCircle.layer.borderColor = Palette.cardStroke.cgColor
        iconCircle.translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Palette.accent
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold).withDesign(.rounded)
            ?? .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center

        messageLabel.font = .systemFont(ofSize: 14)
        messageLabel.textColor = Palette.secondaryText
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        // Primary CTA: SignatureGradient fill per the theme's "Buttons" spec.
        var config = UIButton.Configuration.filled()
        config.title = "Retry"
        config.baseBackgroundColor = .clear
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 10, leading: 20, bottom: 10, trailing: 20)
        actionButton.configuration = config
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [iconCircle, titleLabel, messageLabel, actionButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.setCustomSpacing(20, after: iconCircle)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconCircle.heightAnchor.constraint(equalToConstant: 88),
            iconCircle.widthAnchor.constraint(equalToConstant: 88),
            iconView.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        Palette.applySignatureGradient(to: actionButton, cornerRadius: actionButton.bounds.height / 2)
    }

    func showNoVideos() {
        iconView.image = UIImage(systemName: "film")
        titleLabel.text = "No Videos Found"
        messageLabel.text = "Videos from your Photos library will appear here."
        actionButton.isHidden = true
        isHidden = false
    }

    func showNoMatches() {
        iconView.image = UIImage(systemName: "magnifyingglass")
        titleLabel.text = "No Matches"
        messageLabel.text = "Try adjusting your filters."
        actionButton.isHidden = true
        isHidden = false
    }

    func showDenied() {
        iconView.image = UIImage(systemName: "lock.shield")
        titleLabel.text = "Photos Access Required"
        messageLabel.text = "Enable Photos access in Settings to view your videos."
        actionButton.setTitle("Open Settings", for: .normal)
        actionButton.isHidden = false
        isHidden = false
    }

    func hide() { isHidden = true }

    @objc private func actionTapped() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        onAction?()
    }
}

// MARK: - SelectionSummaryBar

// Floating card, inset from the screen edges on all sides, with a fixed
// height. The old version was pinned edge-to-edge with only its top
// corners rounded and *no height or bottom constraint at all* — its
// height was left for Auto Layout to guess at (nothing pinned its bottom
// edge or gave it an explicit height), so the rendered bar didn't
// actually match the `preferredHeight(in:)` value the rest of the
// controller used to offset it and pad the collection view. That's what
// let rows underneath show through around/behind it. Giving the card a
// real, explicit height removes that ambiguity entirely.
private final class SelectionSummaryBar: UIView {
    static let height: CGFloat = 64

    var onSelectAll: (() -> Void)?
    var onDelete: (() -> Void)?
    var onShare: (() -> Void)?

    private let countLabel = UILabel()
    private let selectAllButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Near-opaque glass so content underneath doesn't distract, with the
        // theme's radiusL (26) corner and hairline stroke.
        backgroundColor = Palette.panel
        layer.cornerRadius = 26
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Palette.cardStroke.cgColor
        // Shadow lives on this view's own layer, so clipsToBounds must stay
        // false — the rounded background still reads correctly because a
        // UIView's backgroundColor fills its layer's shape (cornerRadius
        // included) regardless of clipsToBounds.
        clipsToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)

        countLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        countLabel.textColor = .white

        configureSelectAllButton()
        configureShareButton()
        configureDeleteButton()

        let leftStack = UIStackView(arrangedSubviews: [countLabel, selectAllButton])
        leftStack.axis = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 2
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = UIStackView(arrangedSubviews: [shareButton, deleteButton])
        rightStack.axis = .horizontal
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        [leftStack, rightStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: 12)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func configureSelectAllButton() {
        var config = UIButton.Configuration.plain()
        config.title = "Select All"
        config.baseForegroundColor = Palette.accent
        config.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 8)
        selectAllButton.configuration = config
        selectAllButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        selectAllButton.addTarget(self, action: #selector(selectAllTapped), for: .touchUpInside)
    }

    private func configureShareButton() {
        var config = UIButton.Configuration.bordered()
        config.image = UIImage(systemName: "square.and.arrow.up")
        config.cornerStyle = .medium
        config.baseForegroundColor = .white
        config.background.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        shareButton.configuration = config
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)
    }

    private func configureDeleteButton() {
        var config = UIButton.Configuration.filled()
        config.title = "Delete"
        config.image = UIImage(systemName: "trash")
        config.imagePadding = 6
        config.baseBackgroundColor = Palette.danger
        config.baseForegroundColor = .white
        config.cornerStyle = .medium
        config.contentInsets = .init(top: 10, leading: 16, bottom: 10, trailing: 16)
        deleteButton.configuration = config
        deleteButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
    }

    func update(selectedCount: Int, totalBytes: Int64, isAllSelected: Bool) {
        if selectedCount == 0 {
            countLabel.text = "No videos selected"
        } else {
            let sizeText = Self.byteFormatter.string(fromByteCount: totalBytes)
            countLabel.text = "\(selectedCount) selected · \(sizeText)"
        }
        selectAllButton.configuration?.title = isAllSelected ? "Deselect All" : "Select All"
        deleteButton.isEnabled = selectedCount > 0
        deleteButton.alpha = selectedCount > 0 ? 1 : 0.4
        shareButton.isEnabled = selectedCount > 0
        shareButton.alpha = selectedCount > 0 ? 1 : 0.4
    }

    @objc private func selectAllTapped() { onSelectAll?() }
    @objc private func deleteTapped() { onDelete?() }
    @objc private func shareTapped() { onShare?() }

    static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useGB, .useKB]; f.countStyle = .file; return f
    }()
}

// MARK: - FilterSheetViewController

private final class FilterSheetViewController: UIViewController {
    private let filter: VideoFilter
    private var current: VideoFilter
    var onApply: ((VideoFilter) -> Void)?

    init(filter: VideoFilter) {
        self.filter = filter
        self.current = filter
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private let applyButton = UIButton(type: .system)
    private var backgroundGradientLayer: CAGradientLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.background
        let gradientLayer = CAGradientLayer()
        gradientLayer.colors = Palette.backgroundGradient.map(\.cgColor)
        view.layer.insertSublayer(gradientLayer, at: 0)
        backgroundGradientLayer = gradientLayer

        let titleLabel = UILabel()
        titleLabel.text = "Filter Videos"
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold).withDesign(.rounded)
            ?? .boldSystemFont(ofSize: 20)
        titleLabel.textColor = .white

        let durationHeader = makeSectionHeader("Duration")
        let durationSegmented = UISegmentedControl(items: VideoFilter.DurationBucket.allCases.map { $0.rawValue })
        durationSegmented.selectedSegmentIndex = VideoFilter.DurationBucket.allCases.firstIndex(of: current.duration) ?? 0
        durationSegmented.addTarget(self, action: #selector(durationChanged(_:)), for: .valueChanged)
        styleSegmented(durationSegmented)

        let sizeHeader = makeSectionHeader("File Size")
        let sizeSegmented = UISegmentedControl(items: VideoFilter.SizeBucket.allCases.map { $0.rawValue })
        sizeSegmented.selectedSegmentIndex = VideoFilter.SizeBucket.allCases.firstIndex(of: current.size) ?? 0
        sizeSegmented.addTarget(self, action: #selector(sizeChanged(_:)), for: .valueChanged)
        styleSegmented(sizeSegmented)

        let resetButton = UIButton(type: .system)
        var resetConfig = UIButton.Configuration.plain()
        resetConfig.title = "Reset Filters"
        resetConfig.baseForegroundColor = Palette.danger
        resetButton.configuration = resetConfig
        resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)

        // Primary CTA: SignatureGradient fill, applied in viewDidLayoutSubviews
        // once the button has its final bounds.
        var applyConfig = UIButton.Configuration.filled()
        applyConfig.title = "Apply Filters"
        applyConfig.baseBackgroundColor = .clear
        applyConfig.baseForegroundColor = .white
        applyConfig.cornerStyle = .medium
        applyButton.configuration = applyConfig
        applyButton.addTarget(self, action: #selector(applyTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            titleLabel, durationHeader, durationSegmented,
            sizeHeader, sizeSegmented, resetButton, applyButton
        ])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backgroundGradientLayer?.frame = view.bounds
        Palette.applySignatureGradient(to: applyButton, cornerRadius: 10)
    }

    private func styleSegmented(_ s: UISegmentedControl) {
        s.selectedSegmentTintColor = Palette.accent
        s.backgroundColor = Palette.card
        s.setTitleTextAttributes([.foregroundColor: UIColor.white,
                                  .font: UIFont.appRounded(size: 11, weight: .bold)], for: .selected)
        s.setTitleTextAttributes([.foregroundColor: Palette.secondaryText,
                                  .font: UIFont.appRounded(size: 11, weight: .semibold)], for: .normal)
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        // "Section Headers" spec: monospaced bold, uppercase, letter-spaced.
        let l = UILabel()
        l.attributedText = NSAttributedString(
            string: text.uppercased(),
            attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                .foregroundColor: Palette.secondaryText,
                .kern: 1.2
            ]
        )
        return l
    }

    @objc private func durationChanged(_ s: UISegmentedControl) {
        current.duration = VideoFilter.DurationBucket.allCases[s.selectedSegmentIndex]
    }
    @objc private func sizeChanged(_ s: UISegmentedControl) {
        current.size = VideoFilter.SizeBucket.allCases[s.selectedSegmentIndex]
    }
    @objc private func resetTapped() {
        current = VideoFilter()
        onApply?(current)
        dismiss(animated: true)
    }
    @objc private func applyTapped() {
        onApply?(current)
        dismiss(animated: true)
    }
}

// MARK: - Haptics

private enum Haptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
