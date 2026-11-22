//
//  ReverseImageSearchViewController.swift
//  RS Infinity
//

import Combine
import PhotosUI
import SwiftUI
import TipKit
import UIKit

/// Lets MenuView's NavigationStack push the UIKit controller unchanged.
///
/// Important: navigationDestination embeds this representable's UIViewController
/// as a *child* inside SwiftUI's own hosting controller — it is never itself pushed
/// onto the real UINavigationController. That means its `navigationItem` (title, bar
/// buttons) has no effect on the visible nav bar; only SwiftUI's own `.navigationTitle`
/// / `.toolbar` modifiers do. So those live here instead, calling back into the
/// UIKit controller for the actual behavior.
struct ReverseImageSearchView: View {
    @State private var controller = ReverseImageSearchViewController()
    /// MainTab's measured tab bar height (see MenuView). The list runs full-bleed under the tab bar
    /// and pads itself by this much, instead of the host shrinking the view and leaving a black band.
    var bottomInset: CGFloat = 0

    var body: some View {
        ReverseImageSearchControllerRepresentable(controller: controller, bottomInset: bottomInset)
            .ignoresSafeArea(.container, edges: [.top, .bottom])   // background runs under the nav bar
            .toolbarBackground(.hidden, for: .navigationBar)        // transparent bar
            .navigationTitle("Reverse Image Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.presentImagePicker()
                    } label: {
                        Image(systemName: "photo.badge.plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            controller.presentSearchHistory()
                        } label: {
                            Label("Search History", systemImage: "clock.arrow.circlepath")
                        }
                        Button {
                            controller.presentSortOptions()
                        } label: {
                            Label("Sort Results", systemImage: "arrow.up.arrow.down")
                        }
                        Divider()
                        Button {
                            controller.presentAPIKeySheet()
                        } label: {
                            Label("Search Settings", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            controller.presentAPIManager()
                        } label: {
                            Label("API Keys", systemImage: "key.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
    }
}

private struct ReverseImageSearchControllerRepresentable: UIViewControllerRepresentable {
    let controller: ReverseImageSearchViewController
    var bottomInset: CGFloat = 0

    func makeUIViewController(context: Context) -> ReverseImageSearchViewController {
        controller.bottomInset = bottomInset
        return controller
    }
    func updateUIViewController(_ uiViewController: ReverseImageSearchViewController, context: Context) {
        uiViewController.bottomInset = bottomInset
    }
}

/// Surfaces once to explain the long-press switcher on the + button, since a long-press
/// is otherwise a completely invisible affordance. Invalidated the first time someone
/// actually uses the switcher, so it never nags a second time.
struct ProviderSwitchTip: Tip {
    var title: Text {
        Text("Switch Search Source")
    }

    var message: Text? {
        Text("Long-press the + button to jump between Yandex, OpenWeb Ninja, and SerpApi.")
    }

    var image: Image? {
        Image(systemName: "hand.point.up.left.and.text")
    }
}

final class ReverseImageSearchViewController: UIViewController, APIKeyBindable {

    private let service = ReverseImageSearchService()
    private var cancellables = Set<AnyCancellable>()
    /// Live key status (APIKeyStatusCenter): the banner follows syncs and edits without a relaunch.
    private var apiKeyTask: Task<Void, Never>?

    var requiredProviders: [APIProviderID] { ReverseImageSearchConfig.provider.requiredKeys }

    func apiKeysDidChange() { updateAPIKeyBanner() }

    private let providerSwitchTip = ProviderSwitchTip()
    private var tipObservationTask: Task<Void, Never>?
    private var themeCancellable: AnyCancellable?
    private var backgroundCancellable: AnyCancellable?
    /// The user's custom background (Settings), dimmed like every other themed screen.
    private let backgroundImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.isUserInteractionEnabled = false
        let dim = UIView()
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dim.frame = iv.bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        iv.addSubview(dim)
        return iv
    }()
    private let backgroundGradient = CAGradientLayer()
    private var fabBottomConstraint: NSLayoutConstraint?

    /// Height of the host's floating tab bar. The view extends beneath it.
    var bottomInset: CGFloat = 0 {
        didSet { if isViewLoaded { applyBottomInset() } }
    }

    /// Bottom room kept for the floating + button (and the host's tab bar, via `bottomGap`).
    private static let fabClearance: CGFloat = 92

    private var accent: UIColor { UIColor(AccentThemeManager.shared.current.accent) }
    private weak var presentedTipController: UIViewController?

    private var selectedImage: UIImage? {
        didSet { updateHeaderImage() }
    }
    private var results: [ImageMatch] = []
    private var savedLink: String?
    private var currentSort: ResultSortOption = .relevance
    private var hasRecordedHistoryForCurrentResults = false

    /// New: lets results be reordered without re-searching. "Relevance" just means
    /// "whatever order the provider returned them in" — we don't compute our own score.
    private enum ResultSortOption: String, CaseIterable {
        case relevance = "Relevance (Default)"
        case largestImage = "Largest Image First"
        case domain = "Domain (A–Z)"

        func sort(_ matches: [ImageMatch]) -> [ImageMatch] {
            switch self {
            case .relevance:
                return matches
            case .largestImage:
                return matches.sorted { lhs, rhs in
                    let lhsArea = (lhs.imageWidth ?? 0) * (lhs.imageHeight ?? 0)
                    let rhsArea = (rhs.imageWidth ?? 0) * (rhs.imageHeight ?? 0)
                    return lhsArea > rhsArea
                }
            case .domain:
                return matches.sorted { $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending }
            }
        }
    }

    // MARK: Subviews

    private let apiKeyBanner = TapBannerView(
        icon: "key.fill",
        text: "Tap to add your API keys"
    )

    private let imageContainer: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        v.layer.cornerRadius = 20
        v.layer.cornerCurve = .continuous
        v.layer.borderWidth = 1
        v.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        return v
    }()
    private let dashedBorderLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.strokeColor = UIColor.tertiaryLabel.cgColor
        layer.fillColor = UIColor.clear.cgColor
        layer.lineWidth = 1.5
        layer.lineDashPattern = [6, 5]
        return layer
    }()
    private let previewImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.layer.cornerRadius = 14
        iv.layer.cornerCurve = .continuous
        iv.clipsToBounds = true
        iv.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        iv.isUserInteractionEnabled = true
        return iv
    }()
    /// Small "tap to view full-screen" affordance in the corner of the preview, so the
    /// zoomable full-image viewer (which already existed for results) is discoverable
    /// for the person's own photo too, not just search matches.
    private let expandHintView: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
        iv.tintColor = .white
        iv.contentMode = .center
        iv.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        iv.layer.cornerRadius = 14
        iv.clipsToBounds = true
        return iv
    }()
    private let removeImageButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark.circle.fill")
        config.baseForegroundColor = .white
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 22)
        let button = UIButton(configuration: config)
        button.tintColor = .systemRed
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.3
        button.layer.shadowRadius = 3
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        return button
    }()
    private let emptyStateView = ReverseImageSearchViewController.unavailableView(
        systemImage: "photo.on.rectangle.angled",
        title: "No Image",
        message: "Tap the + button to choose an image to reverse-search."
    )

    private let statusContainer: UIView = {
        let v = UIView()
        v.layer.cornerRadius = 14
        v.layer.cornerCurve = .continuous
        return v
    }()
    private let statusIconView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        return iv
    }()
    private let statusSpinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        return spinner
    }()
    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .callout)
        label.numberOfLines = 0
        label.textAlignment = .natural
        return label
    }()

    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(ResultCell.self, forCellReuseIdentifier: ResultCell.reuseID)
        tv.rowHeight = 104
        return tv
    }()
    private let noMatchesView = ReverseImageSearchViewController.unavailableView(
        systemImage: "magnifyingglass",
        title: "No Matches",
        message: nil
    )

    private let addButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
        config.baseForegroundColor = .white
        config.baseBackgroundColor = .systemBlue
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config)
        button.layer.shadowColor = UIColor.systemBlue.cgColor
        button.layer.shadowOpacity = 0.5
        button.layer.shadowRadius = 8
        button.layer.shadowOffset = CGSize(width: 0, height: 3)
        return button
    }()

    /// Small colored badge pinned to the add button's corner showing which search source
    /// is active (Y / O / S). Long-pressing the button surfaces a menu to switch it.
    private let providerBadge: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 10, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.layer.cornerRadius = 9
        label.clipsToBounds = true
        label.layer.borderWidth = 1.5
        label.layer.borderColor = UIColor.black.cgColor
        return label
    }()

    private var isBusy: Bool {
        switch service.state {
        case .uploading, .searching: return true
        default: return false
        }
    }

    /// Builds a native empty/unavailable-state view instead of a hand-rolled one — same
    /// visual language iOS uses system-wide, and it picks up Dynamic Type, dark mode, and
    /// accessibility behavior for free.
    static func unavailableView(systemImage: String, title: String, message: String?) -> UIContentUnavailableView {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: systemImage)
        config.text = title
        config.secondaryText = message
        return UIContentUnavailableView(configuration: config)
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Reverse Image Search"
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        backgroundGradient.colors = AppHeaderTheme.backgroundGradient.map { UIColor($0).cgColor }
        backgroundGradient.startPoint = CGPoint(x: 0.5, y: 0)
        backgroundGradient.endPoint = CGPoint(x: 0.5, y: 1)
        view.layer.insertSublayer(backgroundGradient, at: 0)
        view.insertSubview(backgroundImageView, at: 0)
        backgroundCancellable = AppSettingsStore.shared.$backgroundImage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] image in
                self?.backgroundImageView.image = image
                self?.backgroundImageView.isHidden = image == nil
            }

        Self.configureTipsOnce()
        buildLayout()
        applyTheme()
        themeCancellable = AccentThemeManager.shared.$current
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyTheme() }
        wireActions()
        service.presentingViewController = self
        bindService()
        render(.idle)
        observeProviderSwitchTip()
        apiKeyTask = observeAPIKeys()
    }

    /// TipKit expects `Tips.configure()` to run once for the process lifetime, ideally in
    /// the app's entry point. It's called here (guarded to run only once) so this view
    /// controller works standalone — move it to your `App.init()` if you'd rather configure
    /// it before any screen loads.
    private static var didConfigureTips = false
    private static func configureTipsOnce() {
        guard !didConfigureTips else { return }
        didConfigureTips = true
        try? Tips.configure([.displayFrequency(.immediate)])
    }

    private func observeProviderSwitchTip() {
        tipObservationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await shouldDisplay in self.providerSwitchTip.shouldDisplayUpdates {
                if shouldDisplay, self.presentedTipController == nil {
                    let popover = TipUIPopoverViewController(self.providerSwitchTip, sourceItem: self.addButton)
                    self.present(popover, animated: true)
                    self.presentedTipController = popover
                } else if !shouldDisplay {
                    self.presentedTipController?.dismiss(animated: true)
                    self.presentedTipController = nil
                }
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        let bar = UINavigationBarAppearance()
        bar.configureWithTransparentBackground()
        bar.titleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 17, weight: .heavy)]
        navigationItem.standardAppearance = bar
        navigationItem.scrollEdgeAppearance = bar
        updateAPIKeyBanner()
        updateProviderSwitcher()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    // MARK: Layout

    private func buildLayout() {
        let overflowMenu = UIMenu(title: "", children: [
            UIAction(title: "Search History", image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in
                self?.presentSearchHistory()
            },
            UIAction(title: "Sort Results", image: UIImage(systemName: "arrow.up.arrow.down")) { [weak self] _ in
                self?.presentSortOptions()
            },
            UIAction(title: "Search Settings", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentAPIKeySheet()
            },
            UIAction(title: "API Keys", image: UIImage(systemName: "key.fill")) { [weak self] _ in
                self?.presentAPIManager()
            }
        ])
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: overflowMenu),
            UIBarButtonItem(image: UIImage(systemName: "photo.badge.plus"), style: .plain, target: self, action: #selector(presentImagePicker))
        ]

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        [apiKeyBanner, imageContainer, statusContainer, tableView, addButton, providerBadge].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        imageContainer.addSubview(previewImageView)
        imageContainer.addSubview(emptyStateView)
        previewImageView.addSubview(expandHintView)
        imageContainer.addSubview(removeImageButton)
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        expandHintView.translatesAutoresizingMaskIntoConstraints = false
        removeImageButton.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.layer.addSublayer(dashedBorderLayer)

        statusContainer.addSubview(statusIconView)
        statusContainer.addSubview(statusSpinner)
        statusContainer.addSubview(statusLabel)
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusSpinner.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        tableView.addSubview(noMatchesView)
        noMatchesView.translatesAutoresizingMaskIntoConstraints = false

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            apiKeyBanner.topAnchor.constraint(equalTo: guide.topAnchor),
            apiKeyBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            apiKeyBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            imageContainer.topAnchor.constraint(equalTo: apiKeyBanner.bottomAnchor, constant: 12),
            imageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            imageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            imageContainer.heightAnchor.constraint(equalToConstant: 220),

            previewImageView.topAnchor.constraint(equalTo: imageContainer.topAnchor, constant: 14),
            previewImageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor, constant: 14),
            previewImageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor, constant: -14),
            previewImageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: -14),

            expandHintView.bottomAnchor.constraint(equalTo: previewImageView.bottomAnchor, constant: -8),
            expandHintView.trailingAnchor.constraint(equalTo: previewImageView.trailingAnchor, constant: -8),
            expandHintView.widthAnchor.constraint(equalToConstant: 28),
            expandHintView.heightAnchor.constraint(equalToConstant: 28),

            removeImageButton.topAnchor.constraint(equalTo: previewImageView.topAnchor, constant: 6),
            removeImageButton.trailingAnchor.constraint(equalTo: previewImageView.trailingAnchor, constant: -6),

            emptyStateView.centerXAnchor.constraint(equalTo: imageContainer.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: imageContainer.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: imageContainer.leadingAnchor, constant: 16),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: imageContainer.trailingAnchor, constant: -16),

            statusContainer.topAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: 12),
            statusContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            statusIconView.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 14),
            statusIconView.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 24),
            statusIconView.heightAnchor.constraint(equalToConstant: 24),

            statusSpinner.centerXAnchor.constraint(equalTo: statusIconView.centerXAnchor),
            statusSpinner.centerYAnchor.constraint(equalTo: statusIconView.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: statusIconView.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -14),
            statusLabel.topAnchor.constraint(equalTo: statusContainer.topAnchor, constant: 12),
            statusLabel.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            noMatchesView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            noMatchesView.topAnchor.constraint(equalTo: tableView.topAnchor, constant: 60),

            addButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            addButton.widthAnchor.constraint(equalToConstant: 52),
            addButton.heightAnchor.constraint(equalToConstant: 52),

            providerBadge.widthAnchor.constraint(equalToConstant: 18),
            providerBadge.heightAnchor.constraint(equalToConstant: 18),
            providerBadge.centerXAnchor.constraint(equalTo: addButton.trailingAnchor, constant: -3),
            providerBadge.centerYAnchor.constraint(equalTo: addButton.topAnchor, constant: 3)
        ])

        tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor).isActive = true
        let fabBottom = addButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20)
        fabBottom.isActive = true
        fabBottomConstraint = fabBottom
        applyBottomInset()

        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none

        apiKeyBanner.isHidden = true
        statusContainer.isHidden = true
        noMatchesView.isHidden = true
        updateHeaderImage()
        updateProviderSwitcher()

        let previewTap = UITapGestureRecognizer(target: self, action: #selector(previewTapped))
        previewImageView.addGestureRecognizer(previewTap)
    }

    private func applyBottomInset() {
        tableView.contentInset.bottom = bottomInset + Self.fabClearance
        fabBottomConstraint?.constant = -(20 + bottomInset)
    }

    private func applyTheme() {
        let theme = AccentThemeManager.shared.current
        view.tintColor = UIColor(theme.accent)
        navigationController?.navigationBar.tintColor = UIColor(theme.accent)
        var config = addButton.configuration
        config?.baseBackgroundColor = UIColor(theme.fab)
        addButton.configuration = config
        addButton.layer.shadowColor = UIColor(theme.fab).cgColor
        tableView.reloadData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backgroundGradient.frame = view.bounds
        backgroundImageView.frame = view.bounds
        dashedBorderLayer.frame = imageContainer.bounds
        dashedBorderLayer.path = UIBezierPath(roundedRect: imageContainer.bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 20).cgPath
    }

    private func wireActions() {
        apiKeyBanner.onTap = { [weak self] in
            guard let self else { return }
            APIKeyUIKitBinder.presentManager(for: self.missingProviders.first, from: self)
        }
        removeImageButton.addTarget(self, action: #selector(clearImage), for: .touchUpInside)
        addButton.addTarget(self, action: #selector(presentImagePicker), for: .touchUpInside)
        addButton.addTarget(self, action: #selector(addButtonTouchDown), for: .touchDown)
        addButton.addTarget(self, action: #selector(addButtonTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    private func bindService() {
        service.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.render(state) }
            .store(in: &cancellables)
    }

    // MARK: State rendering

    private func render(_ state: SearchState) {
        addButton.isEnabled = !isBusy
        addButton.alpha = isBusy ? 0.5 : 1
        navigationItem.rightBarButtonItems?.last?.isEnabled = !isBusy // photo.badge.plus item

        switch state {
        case .idle:
            statusContainer.isHidden = true
            statusSpinner.stopAnimating()
            setResults([])

        case .uploading:
            showStatus("Uploading image…", icon: "icloud.and.arrow.up", spinning: true, isError: false)

        case .searching:
            showStatus("Searching…", icon: "sparkle.magnifyingglass", spinning: true, isError: false)

        case .results(let matches):
            statusContainer.isHidden = true
            statusSpinner.stopAnimating()
            setResults(matches)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            recordHistoryIfNeeded(matches)

        case .error(let message):
            showStatus(message, icon: "exclamationmark.triangle.fill", spinning: false, isError: true)
            setResults([])
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func showStatus(_ text: String, icon: String, spinning: Bool, isError: Bool) {
        statusContainer.isHidden = false
        statusContainer.backgroundColor = isError ? UIColor.systemRed.withAlphaComponent(0.1) : accent.withAlphaComponent(0.12)
        statusLabel.text = text
        statusLabel.textColor = isError ? .systemRed : .white
        statusIconView.tintColor = isError ? .systemRed : accent
        statusIconView.image = UIImage(systemName: icon)

        if spinning {
            statusSpinner.startAnimating()
            statusIconView.isHidden = true
        } else {
            statusSpinner.stopAnimating()
            statusIconView.isHidden = false
        }
    }

    private func setResults(_ matches: [ImageMatch]) {
        results = currentSort.sort(matches)
        UIView.transition(with: tableView, duration: 0.25, options: .transitionCrossDissolve) {
            self.tableView.reloadData()
        }
        noMatchesView.isHidden = !(matches.isEmpty && isResultsStateActive)
        tableView.refreshControl?.endRefreshing()
    }

    /// Saves a history entry the first time a given result set finishes loading — guarded
    /// so restoring an old entry (which re-enters `.results`) doesn't create a duplicate,
    /// and so re-sorting the same results doesn't either.
    private func recordHistoryIfNeeded(_ matches: [ImageMatch]) {
        guard !hasRecordedHistoryForCurrentResults, let image = selectedImage, !matches.isEmpty else { return }
        hasRecordedHistoryForCurrentResults = true
        SearchHistoryStore.shared.record(image: image, provider: ReverseImageSearchConfig.provider, matches: matches)
    }

    func presentSortOptions() {
        let sheet = UIAlertController(title: "Sort Results", message: nil, preferredStyle: .actionSheet)
        for option in ResultSortOption.allCases {
            let isCurrent = option == currentSort
            sheet.addAction(UIAlertAction(title: isCurrent ? "✓ \(option.rawValue)" : option.rawValue, style: .default) { [weak self] _ in
                self?.applySort(option)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(sheet, animated: true)
    }

    private func applySort(_ option: ResultSortOption) {
        guard option != currentSort else { return }
        currentSort = option
        UISelectionFeedbackGenerator().selectionChanged()
        setResults(results)
    }

    func presentSearchHistory() {
        let historyVC = SearchHistoryViewController()
        historyVC.onSelect = { [weak self] entry in
            self?.restoreHistory(entry)
        }
        present(UINavigationController(rootViewController: historyVC), animated: true)
    }

    /// Restoring is instant — no re-upload, no re-search — since the entry already has
    /// its matches. This intentionally bypasses `service.search`, so it feeds the results
    /// straight through the same rendering pipeline via `service.state`.
    private func restoreHistory(_ entry: SearchHistoryEntry) {
        service.cancel()
        selectedImage = entry.thumbnail
        hasRecordedHistoryForCurrentResults = true // already in history — don't re-record
        service.showResults(entry.matches)
    }

    @objc private func pulledToRefresh() {
        guard let image = selectedImage, !isBusy else {
            tableView.refreshControl?.endRefreshing()
            return
        }
        hasRecordedHistoryForCurrentResults = false
        service.search(image: image)
    }

    private var isResultsStateActive: Bool {
        if case .results = service.state { return true }
        return false
    }

    private func updateHeaderImage() {
        previewImageView.isHidden = selectedImage == nil
        removeImageButton.isHidden = selectedImage == nil
        expandHintView.isHidden = selectedImage == nil
        emptyStateView.isHidden = selectedImage != nil
        dashedBorderLayer.isHidden = selectedImage != nil
        previewImageView.image = selectedImage
    }

    /// New: tapping the person's own photo opens the same zoomable viewer used for
    /// result thumbnails, instead of being a dead tap target.
    @objc private func previewTapped() {
        guard let image = selectedImage else { return }
        let viewer = FullImageViewController(image: image, sourceURL: nil) { [weak self] img in
            self?.saveImage(img)
        }
        present(UINavigationController(rootViewController: viewer), animated: true)
    }

    /// Banner names exactly what's missing for the selected source; hidden while the engine loads.
    private func updateAPIKeyBanner() {
        let missing = missingProviders
        apiKeyBanner.isHidden = missing.isEmpty
        if !missing.isEmpty { apiKeyBanner.setText(APIKeyUIKitBinder.missingText(missing)) }
    }

    // MARK: Provider switcher (long-press the + button)

    private func updateProviderSwitcher() {
        let current = ReverseImageSearchConfig.provider

        let actions = ReverseSearchProvider.allCases.map { provider in
            UIAction(
                title: provider.displayName,
                image: UIImage(systemName: Self.iconName(for: provider)),
                state: provider == current ? .on : .off
            ) { [weak self] _ in
                self?.switchProvider(to: provider)
            }
        }
        addButton.menu = UIMenu(title: "Search Source", options: [.displayInline], children: actions)
        addButton.showsMenuAsPrimaryAction = false // tap still picks a photo; long-press shows this menu

        UIView.transition(with: providerBadge, duration: 0.2, options: .transitionCrossDissolve) {
            self.providerBadge.text = Self.badgeLetter(for: current)
            self.providerBadge.backgroundColor = Self.badgeColor(for: current)
        }
    }

    private func popBadge() {
        UIView.animate(withDuration: 0.15, animations: {
            self.providerBadge.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        }) { _ in
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0.8, options: []) {
                self.providerBadge.transform = .identity
            }
        }
    }

    private func switchProvider(to provider: ReverseSearchProvider) {
        guard provider != ReverseImageSearchConfig.provider else { return }
        ReverseImageSearchConfig.provider = provider
        updateProviderSwitcher()
        popBadge()
        updateAPIKeyBanner()
        UISelectionFeedbackGenerator().selectionChanged()
        providerSwitchTip.invalidate(reason: .actionPerformed)

        // Quick-switching mid-flow is the whole point of putting this on the + button,
        // so if there's already an image loaded, re-run the search against the new source.
        if let image = selectedImage {
            hasRecordedHistoryForCurrentResults = false
            service.search(image: image)
        }
    }

    private static func iconName(for provider: ReverseSearchProvider) -> String {
        switch provider {
        case .yandex: return "bolt.fill"
        case .openWebNinja: return "network"
        case .serpApi: return "magnifyingglass"
        }
    }

    private static func badgeLetter(for provider: ReverseSearchProvider) -> String {
        switch provider {
        case .yandex: return "Y"
        case .openWebNinja: return "O"
        case .serpApi: return "S"
        }
    }

    private static func badgeColor(for provider: ReverseSearchProvider) -> UIColor {
        switch provider {
        case .yandex: return .systemYellow
        case .openWebNinja: return .systemTeal
        case .serpApi: return .systemPurple
        }
    }

    // MARK: Actions

    @objc func presentImagePicker() {
            addButton.imageView?.addSymbolEffect(.bounce, options: .nonRepeating)

        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Search Settings: source picker + key status rows (keys live in API Manager).
    @objc func presentAPIKeySheet() {
        let sheet = SearchSettingsViewController()
        sheet.onDismiss = { [weak self] in
            self?.updateAPIKeyBanner()
            self?.updateProviderSwitcher()
        }
        present(UINavigationController(rootViewController: sheet), animated: true)
    }

    @objc func presentAPIManager() {
        APIKeyUIKitBinder.presentManager(for: missingProviders.first, from: self)
    }

    @objc private func clearImage() {
        selectedImage = nil
        service.cancel()
    }

    @objc private func addButtonTouchDown() {
        UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.addButton.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }
    }

    @objc private func addButtonTouchUp() {
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.6, options: [.allowUserInteraction]) {
            self.addButton.transform = .identity
        }
    }

    deinit {
        tipObservationTask?.cancel()
        apiKeyTask?.cancel()
    }

    private func saveImage(_ image: UIImage, match: ImageMatch? = nil) {
        ImageSaver().save(image) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let alert = UIAlertController(title: "Save Error", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                    self.present(alert, animated: true)
                } else {
                    InboxStore.shared.addSavedReverseImage(
                        image,
                        title: match?.displayTitle ?? "Saved Image",
                        subtitle: match?.host ?? "Reverse Image Search"
                    )
                }
            }
        }
    }
}

// MARK: - PHPickerViewControllerDelegate

extension ReverseImageSearchViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let self, let image = object as? UIImage else { return }
            DispatchQueue.main.async {
                self.selectedImage = image
                self.hasRecordedHistoryForCurrentResults = false
                self.service.search(image: image)
            }
        }
    }
}

// MARK: - UITableViewDataSource / Delegate

extension ReverseImageSearchViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        results.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ResultCell.reuseID, for: indexPath) as! ResultCell
        let result = results[indexPath.row]
        cell.configure(with: result, isSaved: result.link == savedLink)
        cell.onSave = { [weak self] image, completion in
            guard let self else { completion(); return }
            Task {
                let best = await FullResolutionImageFetcher.fetch(for: result, fallback: image)
                self.saveImage(best, match: result)
                self.savedLink = result.link
                completion()
            }
        }
        cell.onTapThumbnail = { [weak self] image in
            guard let self else { return }
            let viewer = FullImageViewController(image: image, match: result, sourceURL: result.sourceURL) { [weak self] img in
                self?.saveImage(img, match: result)
            }
            self.present(UINavigationController(rootViewController: viewer), animated: true)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.row < results.count else { return nil }
        let result = results[indexPath.row]

        let share = UIContextualAction(style: .normal, title: "Share") { [weak self] _, _, completion in
            guard let self, let url = result.sourceURL else { completion(false); return }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            self.present(activity, animated: true)
            completion(true)
        }
        share.backgroundColor = accent
        share.image = UIImage(systemName: "square.and.arrow.up")

        let copy = UIContextualAction(style: .normal, title: "Copy Link") { _, _, completion in
            UIPasteboard.general.string = result.link
            completion(true)
        }
        copy.backgroundColor = .systemGray
        copy.image = UIImage(systemName: "doc.on.doc")

        return UISwipeActionsConfiguration(actions: [share, copy])
    }
}

final class ResultCell: UITableViewCell {
    static let reuseID = "ResultCell"

    /// Called when the user taps Save. The completion should be invoked once the caller has
    /// finished (fetching the full-resolution image and kicking off the actual save) so the
    /// cell can stop its spinner and flip to the "saved" state.
    var onSave: ((UIImage, @escaping () -> Void) -> Void)?
    var onTapThumbnail: ((UIImage) -> Void)?

    private let loader = ImageLoader()
    private var cancellables = Set<AnyCancellable>()

    /// Card wrapper so rows read as distinct, tappable tiles with breathing room between
    /// them, instead of a flat plain-style list with hairline separators.
    private let cardView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        v.layer.cornerRadius = 16
        v.layer.cornerCurve = .continuous
        v.layer.borderWidth = 1
        v.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        return v
    }()
    private let thumbnailView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 10
        iv.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        iv.isUserInteractionEnabled = true
        return iv
    }()
    private let placeholderIcon: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "photo"))
        iv.tintColor = .secondaryLabel
        iv.contentMode = .scaleAspectFit
        return iv
    }()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private let hostLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 16, weight: .semibold)
        l.textColor = .white
        l.numberOfLines = 1
        return l
    }()
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.textColor = .secondaryLabel
        l.numberOfLines = 1
        return l
    }()
    private let sizeLabel: UILabel = {
        let l = UILabel()
        l.font = .preferredFont(forTextStyle: .caption2)
        l.textColor = .secondaryLabel
        return l
    }()
    private let saveButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        b.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 20), forImageIn: .normal)
        return b
    }()
    private let saveSpinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.hidesWhenStopped = true
        return s
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        buildLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildLayout() {
        selectionStyle = .none
        backgroundColor = .clear

        let textStack = UIStackView(arrangedSubviews: [hostLabel, titleLabel, sizeLabel])
        textStack.axis = .vertical
        textStack.spacing = 4

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        [thumbnailView, placeholderIcon, spinner, textStack, saveButton, saveSpinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            cardView.addSubview($0)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(thumbnailTapped))
        thumbnailView.addGestureRecognizer(tap)

        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            thumbnailView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            thumbnailView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 76),
            thumbnailView.heightAnchor.constraint(equalToConstant: 76),

            placeholderIcon.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),
            placeholderIcon.widthAnchor.constraint(equalToConstant: 28),
            placeholderIcon.heightAnchor.constraint(equalToConstant: 28),

            spinner.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -8),

            saveButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            saveButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            saveButton.widthAnchor.constraint(equalToConstant: 32),

            saveSpinner.centerXAnchor.constraint(equalTo: saveButton.centerXAnchor),
            saveSpinner.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor)
        ])
    }

    func configure(with result: ImageMatch, isSaved: Bool) {
        hostLabel.text = result.host
        titleLabel.text = result.displayTitle
        sizeLabel.text = result.imageSizeLabel
        setSaved(isSaved)

        thumbnailView.image = nil
        placeholderIcon.isHidden = false
        spinner.startAnimating()

        loader.$image
            .receive(on: DispatchQueue.main)
            .sink { [weak self] image in
                guard let self else { return }
                self.thumbnailView.image = image
                self.placeholderIcon.isHidden = image != nil
                self.saveButton.isEnabled = image != nil
            }
            .store(in: &cancellables)

        loader.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in
                if loading { self?.spinner.startAnimating() } else { self?.spinner.stopAnimating() }
            }
            .store(in: &cancellables)

        if let url = result.thumbnailURL {
            loader.load(from: url)
        }
    }

    private func setSaved(_ saved: Bool) {
        saveButton.tintColor = saved ? .systemGreen : UIColor(AccentThemeManager.shared.current.accent)
        saveButton.setImage(UIImage(systemName: saved ? "checkmark.circle.fill" : "square.and.arrow.down"), for: .normal)
    }

    private func setSaving(_ saving: Bool) {
        saveButton.isEnabled = !saving
        if saving {
            saveButton.setImage(nil, for: .normal)
            saveSpinner.startAnimating()
        } else {
            saveSpinner.stopAnimating()
            saveButton.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        }
    }

    @objc private func saveTapped() {
        guard let image = thumbnailView.image else { return }
        setSaving(true)
        onSave?(image) { [weak self] in
            guard let self else { return }
            self.setSaving(false)
            self.setSaved(true)
        }
    }

    @objc private func thumbnailTapped() {
        guard let image = thumbnailView.image else { return }
        onTapThumbnail?(image)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancellables.removeAll()
        loader.cancel()
        onSave = nil
        onTapThumbnail = nil
        setSaving(false)
        setSaved(false)
    }
}
