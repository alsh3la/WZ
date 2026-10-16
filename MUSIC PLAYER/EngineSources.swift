//
//  LibUI.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  EngineSources.swift
//  Music Engine UI: LibUI bridge, hub, hosts, sources / add source / source file screens.
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import MediaPlayer

// =============================================================================
// MARK: - Music Engine UI (merged from MusicEngineViewControllers.swift)
// =============================================================================
//
//  Everything UI-facing for the Engine ("Sources") module:
//
//  MusicHubViewController       — pill switch between "Local" (FileListViewController)
//                                  and "Sources" (the Engine module).
//  EngineSourcesViewController  — header, search, source chips, results, mini player.
//  AddEngineSourceViewController / EngineSourceFileViewController — manifest
//                                  add / view / edit.
//  EngineTracklistViewController / EnginePinnedTracklistsViewController — album /
//                                  playlist detail + pinned list.
//  EngineNowPlayingView         — SwiftUI clone of MusicNowPlayingView for Engine tracks.
//
//  The screens below share the Music tab's look (LibraryTheme colours, the
//  Library background, 46pt artwork rows, accent capsules, progress-line mini
//  player) via the `LibUI` bridge, so Local and Sources read as one app.
//  Push/present MusicHubViewController wherever MyMusic is opened from.

// MARK: Library look → UIKit

/// `LibraryTheme` colours as UIColors, so UIKit views match the SwiftUI Music tab exactly.
enum LibUI {
    static let accent     = UIColor(LibraryTheme.accent)
    static let accentSoft = UIColor(LibraryTheme.accentSoft)
    static let secondary  = UIColor(LibraryTheme.secondary)
    static let tile       = UIColor(LibraryTheme.tile)
    static let card       = UIColor(LibraryTheme.card)
    static let stroke     = UIColor(LibraryTheme.stroke)
    static let bar        = UIColor(LibraryTheme.bar)
    static let fab        = UIColor(LibraryTheme.fab)
}

extension UIViewController {
    /// Puts the shared Library background behind this controller's content.
    func installLibraryBackdrop() {
        let host = UIHostingController(rootView: LibraryBackground())
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.insertSubview(host.view, at: 0)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }
}

extension UITextField {
    /// Inset the text from the left edge (used by the Add Source field).
    func setLeftPaddingPoints(_ amount: CGFloat) {
        leftView = UIView(frame: CGRect(x: 0, y: 0, width: amount, height: 1))
        leftViewMode = .always
    }
}

func libraryRoundedFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    let base = UIFont.systemFont(ofSize: size, weight: weight)
    guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
    return UIFont(descriptor: descriptor, size: size)
}

/// Eyebrow + heavy rounded title, same rhythm as `LibraryHeader`.
private final class EngineHeaderView: UIView {
    init(eyebrow: String, title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let eyebrowLabel = UILabel()
        eyebrowLabel.attributedText = NSAttributedString(string: eyebrow.uppercased(), attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .bold),
            .kern: 2.4,
            .foregroundColor: LibUI.accentSoft,
        ])
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = libraryRoundedFont(34, .heavy)
        titleLabel.textColor = .white

        let stack = UIStackView(arrangedSubviews: [eyebrowLabel, titleLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Loads a remote cover into an image view, ignoring stale results on reuse.
@MainActor
final class EngineArtworkBinder {
    private weak var imageView: UIImageView?
    private var urlString: String?
    private var task: Task<Void, Never>?

    init(_ imageView: UIImageView) { self.imageView = imageView }

    func cancel() {
        task?.cancel()
        task = nil
        urlString = nil
    }

    func set(urlString: String?, placeholder: UIImage?) {
        task?.cancel()
        self.urlString = urlString
        guard let urlString else {
            imageView?.image = placeholder
            return
        }
        if let cached = EngineArtworkLoader.shared.cachedImage(for: urlString) {
            imageView?.image = cached
            return
        }
        imageView?.image = placeholder
        task = Task { [weak self] in
            guard let image = await EngineArtworkLoader.shared.load(urlString) else { return }
            guard let self, self.urlString == urlString else { return }
            self.imageView?.image = image
        }
    }
}

// MARK: - Hub (Local | Sources switch)

final class MusicHubViewController: UIViewController {

    private let modeControl: UISegmentedControl = {
        let sc = UISegmentedControl(items: ["Local", "Sources"])
        sc.selectedSegmentTintColor = LibUI.accent
        sc.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        sc.setTitleTextAttributes([.foregroundColor: DS.textSecond, .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        sc.backgroundColor = LibUI.card
        sc.translatesAutoresizingMaskIntoConstraints = false
        return sc
    }()

    private let containerView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// "Local" is now the SwiftUI Music tab above (the old UIKit FileListViewController
    /// no longer exists in the project).
    private lazy var localVC: UIViewController = UIHostingController(rootView: MusicView(showsSourcesEntry: false))
    private lazy var sourcesVC = EngineSourcesViewController()

    private lazy var pinnedButton = UIBarButtonItem(
        image: UIImage(systemName: "pin.fill"),
        primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(EnginePinnedTracklistsViewController(), animated: true)
        }
    )

    private static let lastModeKey = "MusicHub.lastMode"

    enum Mode: Int { case local = 0, sources = 1 }

    private let forcedInitialMode: Mode?

    /// - Parameter initialMode: pass `.sources` to open straight into the
    ///   Sources tab (e.g. from the "Media Sources" side-menu item). Leave
    ///   `nil` to restore whichever tab the person had open last.
    init(initialMode: Mode? = nil) {
        self.forcedInitialMode = initialMode
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        title = "Music"

        navigationItem.titleView = self.modeControl
        self.modeControl.addTarget(self, action: #selector(self.modeChanged), for: .valueChanged)

        view.addSubview(self.containerView)
        NSLayoutConstraint.activate([
            self.containerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.containerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let startIndex = self.forcedInitialMode?.rawValue ?? UserDefaults.standard.integer(forKey: Self.lastModeKey)
        self.modeControl.selectedSegmentIndex = startIndex
        self.show(index: startIndex, animated: false)
    }

    @objc private func modeChanged() {
        UserDefaults.standard.set(self.modeControl.selectedSegmentIndex, forKey: Self.lastModeKey)
        self.show(index: self.modeControl.selectedSegmentIndex, animated: true)
    }

    private func show(index: Int, animated: Bool) {
        let incoming: UIViewController = index == 0 ? self.localVC : self.sourcesVC
        let outgoing = self.children.first { $0 !== incoming }
        self.navigationItem.rightBarButtonItem = index == 1 ? self.pinnedButton : nil

        guard incoming.parent == nil else { return }

        self.addChild(incoming)
        incoming.view.translatesAutoresizingMaskIntoConstraints = false
        self.containerView.addSubview(incoming.view)
        NSLayoutConstraint.activate([
            incoming.view.topAnchor.constraint(equalTo: self.containerView.topAnchor),
            incoming.view.leadingAnchor.constraint(equalTo: self.containerView.leadingAnchor),
            incoming.view.trailingAnchor.constraint(equalTo: self.containerView.trailingAnchor),
            incoming.view.bottomAnchor.constraint(equalTo: self.containerView.bottomAnchor),
        ])
        incoming.view.alpha = animated ? 0 : 1
        incoming.didMove(toParent: self)

        let cleanup = {
            outgoing?.willMove(toParent: nil)
            outgoing?.view.removeFromSuperview()
            outgoing?.removeFromParent()
        }

        if animated {
            UIView.animate(withDuration: 0.2, animations: { incoming.view.alpha = 1 }, completion: { _ in cleanup() })
        } else {
            cleanup()
        }
    }
}

// MARK: - Tracklist host (opens a pinned album/playlist from MusicView)

struct EngineTracklistHost: UIViewControllerRepresentable {
    let tracklist: EngineTracklist
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = EngineTracklistViewController(tracklist: tracklist)
        vc.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { _ in dismiss() }
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.overrideUserInterfaceStyle = .dark
        nav.navigationBar.tintColor = LibUI.accent
        return nav
    }

    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
}

// MARK: - Sources host (SwiftUI → UIKit bridge, used by MusicView)

struct EngineSourcesHost: UIViewControllerRepresentable {
    let startAtAdd: Bool
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let hub = MusicHubViewController(initialMode: .sources)
        hub.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { _ in dismiss() }
        )
        let nav = UINavigationController(rootViewController: hub)
        nav.overrideUserInterfaceStyle = .dark
        nav.navigationBar.tintColor = LibUI.accent
        if startAtAdd {
            nav.pushViewController(AddEngineSourceViewController(), animated: false)
        }
        return nav
    }

    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
}

// MARK: - Sources screen

final class EngineSourcesViewController: UIViewController,
                                          UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout,
                                          UITableViewDataSource, UITableViewDelegate,
                                          UISearchBarDelegate {

    // Source chips
    private let chipsLayout: UICollectionViewFlowLayout = {
        let l = UICollectionViewFlowLayout()
        l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 8
        l.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        return l
    }()
    private lazy var chipsCollection: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: self.chipsLayout)
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.register(SourceChipCell.self, forCellWithReuseIdentifier: SourceChipCell.id)
        cv.register(AddSourceChipCell.self, forCellWithReuseIdentifier: AddSourceChipCell.id)
        cv.translatesAutoresizingMaskIntoConstraints = false
        return cv
    }()

    private let searchBar: UISearchBar = {
        let sb = UISearchBar()
        sb.searchBarStyle = .minimal
        sb.tintColor = LibUI.accent
        sb.overrideUserInterfaceStyle = .dark
        // Same card-style field as the Music tab's search row.
        let field = sb.searchTextField
        field.backgroundColor = LibUI.card
        field.textColor = .white
        field.layer.cornerRadius = 16
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = LibUI.stroke.cgColor
        field.clipsToBounds = true
        field.leftView?.tintColor = LibUI.secondary
        field.attributedPlaceholder = NSAttributedString(
            string: "Search sources, songs, albums",
            attributes: [.foregroundColor: LibUI.secondary]
        )
        sb.translatesAutoresizingMaskIntoConstraints = false
        return sb
    }()

    private let resultsTable: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTrackCell.self, forCellReuseIdentifier: EngineTrackCell.id)
        tv.register(EngineTracklistCell.self, forCellReuseIdentifier: EngineTracklistCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.contentInset.bottom = 16
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.keyboardDismissMode = .onDrag
        return tv
    }()

    private let emptyStateLabel: UILabel = {
        let l = UILabel()
        l.text = "Add a source, then search to play from it."
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.secondary
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let headerView = EngineHeaderView(eyebrow: "Listen · Sources", title: "Sources")
    private let miniPlayerBar = EngineMiniPlayerBar()
    private var miniPlayerBottomConstraint: NSLayoutConstraint!

    private var sources: [EngineSourceConfig] = []
    private var results: [EngineSearchResultItem] = []
    private var searchTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        self.searchBar.delegate = self
        self.chipsCollection.dataSource = self
        self.chipsCollection.delegate = self
        self.resultsTable.dataSource = self
        self.resultsTable.delegate = self

        [self.headerView, self.searchBar, self.chipsCollection, self.resultsTable, self.emptyStateLabel, self.miniPlayerBar].forEach { view.addSubview($0) }

        self.miniPlayerBar.translatesAutoresizingMaskIntoConstraints = false
        self.miniPlayerBottomConstraint = self.miniPlayerBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 72)

        NSLayoutConstraint.activate([
            self.headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            self.headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            self.headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            self.searchBar.topAnchor.constraint(equalTo: self.headerView.bottomAnchor, constant: 8),
            self.searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            self.searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            self.chipsCollection.topAnchor.constraint(equalTo: self.searchBar.bottomAnchor, constant: 6),
            self.chipsCollection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.chipsCollection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.chipsCollection.heightAnchor.constraint(equalToConstant: 46),

            self.resultsTable.topAnchor.constraint(equalTo: self.chipsCollection.bottomAnchor, constant: 4),
            self.resultsTable.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.resultsTable.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.resultsTable.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            self.emptyStateLabel.centerXAnchor.constraint(equalTo: self.resultsTable.centerXAnchor),
            self.emptyStateLabel.topAnchor.constraint(equalTo: self.resultsTable.topAnchor, constant: 48),
            self.emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 40),
            self.emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -40),

            self.miniPlayerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            self.miniPlayerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.miniPlayerBar.heightAnchor.constraint(equalToConstant: 64),
            self.miniPlayerBottomConstraint,
        ])

        self.reloadSources()
        self.observeSourceChanges()
        self.observePlayerState()
        // Without this, sources that declare a `context` block (auth token /
        // session id scraping) never populate `params.context` — their
        // scripts typically just return an empty item list rather than
        // erroring, which looks identical to "no results".
        MediaEngineContextProvider.shared.startMonitoring()

        self.miniPlayerBar.onTap = { [weak self] in self?.presentNowPlayingIfNeeded() }
    }

    private func observeSourceChanges() {
        for name: Notification.Name in [.engineSourceAdded, .engineSourceRemoved, .engineSourceToggled] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reloadSources()
            }
        }
    }

    private func observePlayerState() {
        EnginePlayerState.shared.$currentTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track in self?.updateMiniPlayer() }
            .store(in: &self.cancellables)
        EnginePlayerState.shared.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateMiniPlayer() }
            .store(in: &self.cancellables)
    }

    private func updateMiniPlayer() {
        let state = EnginePlayerState.shared
        let hasTrack = state.currentTrack != nil
        self.miniPlayerBottomConstraint.constant = hasTrack ? -12 : 72
        self.miniPlayerBar.configure(track: state.currentTrack, isPlaying: state.isPlaying)
        self.resultsTable.contentInset.bottom = hasTrack ? 92 : 16
        UIView.animate(withDuration: 0.25) { self.view.layoutIfNeeded() }
    }

    private func presentNowPlayingIfNeeded() {
        guard EnginePlayerState.shared.currentTrack != nil else { return }
        // SwiftUI clone of the Music tab's Now Playing sheet, driven by the
        // Engine's player state (the track is already loading/playing via the
        // playback registry — presenting this never touches the queue).
        let host = UIHostingController(rootView: EngineNowPlayingView())
        host.view.backgroundColor = .black
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 34
        }
        present(host, animated: true)
    }

    private func reloadSources() {
        self.sources = MediaEngineStore.shared.allSources
        self.chipsCollection.reloadData()
    }

    // MARK: Search

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        self.searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            self.results = []
            self.resultsTable.reloadData()
            self.emptyStateLabel.isHidden = false
            return
        }

        let enabledSources = MediaEngineStore.shared.enabledSources
        guard !enabledSources.isEmpty else {
            self.emptyStateLabel.text = "No sources enabled yet — tap + above to add one."
            self.emptyStateLabel.isHidden = false
            return
        }

        // Clear stale results and show feedback immediately — a source
        // that's still gathering context (see waitForFirstContextGather
        // below) can take a few seconds on first search, and a blank
        // screen with no results yet looks identical to "found nothing".
        self.results = []
        self.resultsTable.reloadData()
        self.emptyStateLabel.text = "Searching…"
        self.emptyStateLabel.isHidden = false

        self.searchTask = Task { [weak self] in
            guard let self else { return }
            var tracks: [EngineTrack] = []
            var tracklists: [EngineTracklist] = []
            var firstError: Error?

            await withTaskGroup(of: (tracks: [EngineTrack], tracklists: [EngineTracklist], error: Error?).self) { group in
                for source in enabledSources {
                    group.addTask {
                        // Run all three categories a source might support in
                        // parallel. `noSearchScript` just means this source
                        // doesn't implement that category — expected, not an
                        // error worth surfacing. Anything else (timeout,
                        // script exception, blocked fetch, network failure)
                        // is real and gets reported back.
                        var songs: [EngineTrack] = []
                        var albums: [EngineTracklist] = []
                        var playlists: [EngineTracklist] = []
                        var sourceError: Error?

                        do {
                            // Sources with a `context` block (auth token,
                            // session id, etc.) need it gathered at least
                            // once before their scripts can read
                            // `params.context` — search before that finishes
                            // and their scripts throw on the missing field.
                            // No-op if this source has no context block or
                            // has already gathered once.
                            try await MediaEngineContextProvider.shared.waitForFirstContextGather(sourceId: source.id)
                        } catch {
                            return ([], [], error)
                        }

                        do {
                            songs = try await MediaEngineSearchRunner.shared.search(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }
                        do {
                            albums = try await MediaEngineSearchRunner.shared.searchAlbums(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }
                        do {
                            playlists = try await MediaEngineSearchRunner.shared.searchPlaylists(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }

                        return (songs, albums + playlists, sourceError)
                    }
                }
                for await batch in group {
                    tracks.append(contentsOf: batch.tracks)
                    tracklists.append(contentsOf: batch.tracklists)
                    if firstError == nil { firstError = batch.error }
                }
            }

            guard !Task.isCancelled else { return }
            await MainActor.run {
                // Albums/playlists surface first (mirrors Boppa's grouped
                // results ordering), then songs.
                self.results = tracklists.map { .tracklist($0) } + tracks.map { .track($0) }
                self.resultsTable.reloadData()
                self.emptyStateLabel.isHidden = !self.results.isEmpty
                guard self.results.isEmpty else {
                    self.emptyStateLabel.text = nil
                    return
                }
                if let firstError {
                    // Real failure (timeout / script exception / blocked
                    // fetch / network error) — show what actually happened
                    // instead of a generic "no results" that hides it.
                    self.emptyStateLabel.text = "Search failed: \(firstError.localizedDescription)"
                } else {
                    self.emptyStateLabel.text = "No results across your enabled sources."
                }
            }
        }
    }

    /// `noSearchScript` just means this source doesn't implement that search
    /// category — normal, not worth surfacing as a failure.
    private static func isMeaningfulSearchError(_ error: Error) -> Bool {
        if case EngineRuntimeError.noSearchScript = error { return false }
        return true
    }

    // MARK: Chips

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { self.sources.count + 1 }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.item == self.sources.count {
            return cv.dequeueReusableCell(withReuseIdentifier: AddSourceChipCell.id, for: indexPath)
        }
        let source = self.sources[indexPath.item]
        let cell = cv.dequeueReusableCell(withReuseIdentifier: SourceChipCell.id, for: indexPath) as! SourceChipCell
        cell.configure(name: source.name, isEnabled: MediaEngineStore.shared.isEnabled(id: source.id))
        return cell
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let title = indexPath.item == self.sources.count ? "+ Add" : self.sources[indexPath.item].name
        let width = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]).width + 36
        return CGSize(width: max(width, 64), height: 38)
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        cv.deselectItem(at: indexPath, animated: true)
        if indexPath.item == self.sources.count {
            let addVC = AddEngineSourceViewController()
            navigationController?.pushViewController(addVC, animated: true)
            return
        }
        let source = self.sources[indexPath.item]
        MediaEngineStore.shared.setEnabled(id: source.id, enabled: !MediaEngineStore.shared.isEnabled(id: source.id))
    }

    func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.item < self.sources.count else { return nil }
        let source = self.sources[indexPath.item]
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [
                UIAction(title: "View Source File", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    let fileVC = EngineSourceFileViewController(sourceId: source.id, sourceName: source.name)
                    self?.navigationController?.pushViewController(fileVC, animated: true)
                },
                UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    MediaEngineStore.shared.remove(id: source.id)
                },
            ])
        })
    }

    // MARK: Results table

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { self.results.count }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch self.results[indexPath.row] {
        case .track(let track):
            let cell = tv.dequeueReusableCell(withIdentifier: EngineTrackCell.id, for: indexPath) as! EngineTrackCell
            cell.configure(track: track, isNowPlaying: EnginePlayerState.shared.currentTrack == track)
            return cell
        case .tracklist(let tracklist):
            let cell = tv.dequeueReusableCell(withIdentifier: EngineTracklistCell.id, for: indexPath) as! EngineTracklistCell
            cell.configure(tracklist: tracklist)
            return cell
        }
    }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .tracklist(let tracklist) = self.results[indexPath.row] else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            let isPinned = EnginePinnedTracklistsStore.shared.isPinned(tracklist)
            return UIMenu(children: [
                UIAction(
                    title: isPinned ? "Unpin" : "Pin for Fast Access",
                    image: UIImage(systemName: isPinned ? "pin.slash" : "pin")
                ) { _ in
                    EnginePinnedTracklistsStore.shared.togglePin(tracklist)
                },
            ])
        })
    }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        switch self.results[indexPath.row] {
        case .track(let track):
            // Queue = every .track row in these results, in order — .tracklist
            // rows aren't playable directly so they're skipped, same as
            // EngineTracklistViewController's Play All only queues real tracks.
            let trackQueue = self.results.compactMap { result -> EngineTrack? in
                if case .track(let t) = result { return t } else { return nil }
            }
            MediaEnginePlaybackRegistry.shared.play(track: track, queue: trackQueue)
        case .tracklist(let tracklist):
            self.searchBar.resignFirstResponder()
            let detailVC = EngineTracklistViewController(tracklist: tracklist)
            navigationController?.pushViewController(detailVC, animated: true)
        }
    }
}

// MARK: - Add Source

final class AddEngineSourceViewController: UIViewController, UITextFieldDelegate {

    private let scrollView = UIScrollView()
    private let stack: UIStackView = {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = 16
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    private let inputField: UITextField = {
        let tf = UITextField()
        tf.placeholder = "Manifest URL or paste JSON"
        tf.font = .systemFont(ofSize: 15)
        tf.textColor = DS.textPrimary
        tf.backgroundColor = DS.bgCard
        tf.layer.cornerRadius = 12
        tf.layer.cornerCurve = .continuous
        tf.layer.borderWidth = 1
        tf.layer.borderColor = DS.border.cgColor
        tf.setLeftPaddingPoints(14)
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .whileEditing
        tf.heightAnchor.constraint(equalToConstant: 46).isActive = true
        return tf
    }()

    private let previewCard: UIView = {
        let v = UIView()
        v.backgroundColor = DS.bgCard
        v.layer.cornerRadius = 16
        v.layer.cornerCurve = .continuous
        v.layer.borderWidth = 1
        v.layer.borderColor = DS.border.cgColor
        v.isHidden = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()
    private let previewTitle: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 16, weight: .semibold)
        l.textColor = DS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private let previewSubtitle: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13, weight: .regular)
        l.textColor = DS.textSecond
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let errorLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13, weight: .medium)
        l.textColor = .systemRed
        l.numberOfLines = 0
        l.isHidden = true
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private lazy var saveButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Add Source"
        cfg.baseBackgroundColor = DS.accent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .large
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.save), for: .touchUpInside)
        b.isEnabled = false
        b.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return b
    }()

    private var resolvedConfig: EngineSourceConfig?
    private var resolvedRawManifest: String?
    private var resolveTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        title = "Add Source"
        self.inputField.delegate = self
        self.inputField.addTarget(self, action: #selector(self.inputChanged), for: .editingChanged)

        self.previewCard.addSubview(self.previewTitle)
        self.previewCard.addSubview(self.previewSubtitle)
        NSLayoutConstraint.activate([
            self.previewTitle.topAnchor.constraint(equalTo: self.previewCard.topAnchor, constant: 14),
            self.previewTitle.leadingAnchor.constraint(equalTo: self.previewCard.leadingAnchor, constant: 14),
            self.previewTitle.trailingAnchor.constraint(equalTo: self.previewCard.trailingAnchor, constant: -14),
            self.previewSubtitle.topAnchor.constraint(equalTo: self.previewTitle.bottomAnchor, constant: 4),
            self.previewSubtitle.leadingAnchor.constraint(equalTo: self.previewTitle.leadingAnchor),
            self.previewSubtitle.trailingAnchor.constraint(equalTo: self.previewTitle.trailingAnchor),
            self.previewSubtitle.bottomAnchor.constraint(equalTo: self.previewCard.bottomAnchor, constant: -14),
        ])

        [self.inputField, self.errorLabel, self.previewCard, self.saveButton].forEach { self.stack.addArrangedSubview($0) }
        self.scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self.scrollView)
        self.scrollView.addSubview(self.stack)
        NSLayoutConstraint.activate([
            self.scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            self.stack.topAnchor.constraint(equalTo: self.scrollView.topAnchor, constant: 20),
            self.stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            self.stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.stack.bottomAnchor.constraint(equalTo: self.scrollView.bottomAnchor, constant: -20),
            self.stack.widthAnchor.constraint(equalTo: self.scrollView.widthAnchor, constant: -32),
        ])
    }

    @objc private func inputChanged() {
        self.resolveTask?.cancel()
        self.errorLabel.isHidden = true
        self.previewCard.isHidden = true
        self.saveButton.isEnabled = false
        self.resolvedConfig = nil
        self.resolvedRawManifest = nil

        let text = self.inputField.text ?? ""
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count > 4 else { return }

        self.resolveTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(400)) // debounce
            guard !Task.isCancelled else { return }
            do {
                let resolved = try await MediaSourceImporter.resolve(input: text)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.resolvedConfig = resolved.config
                    self.resolvedRawManifest = resolved.rawManifest
                    self.previewTitle.text = resolved.config.name
                    self.previewSubtitle.text = "v\(resolved.config.version) · \(resolved.config.url)"
                    self.previewCard.isHidden = false
                    self.saveButton.isEnabled = true
                }
            } catch {
                await MainActor.run {
                    self.errorLabel.text = error.localizedDescription
                    self.errorLabel.isHidden = false
                }
            }
        }
    }

    @objc private func save() {
        guard let config = self.resolvedConfig else { return }
        do {
            try MediaEngineStore.shared.add(config, rawManifest: self.resolvedRawManifest)
            self.navigationController?.popViewController(animated: true)
        } catch {
            self.errorLabel.text = error.localizedDescription
            self.errorLabel.isHidden = false
        }
    }
}

// MARK: - Source file (view / edit raw manifest, export)

/// Basic plain-text editor over a source's raw YAML manifest — no syntax
/// highlighting, just a UITextView. Save re-decodes and validates before
/// persisting; Export hands the text to the share sheet as a .yaml file.
final class EngineSourceFileViewController: UIViewController, UITextViewDelegate {
    private let sourceId: String
    private let sourceName: String

    private let textView = UITextView()
    private lazy var saveButton = UIBarButtonItem(title: "Save", style: .done, target: self, action: #selector(saveManifest))
    private lazy var exportButton = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), primaryAction: UIAction { [weak self] _ in self?.exportManifest() })
    private let errorLabel = UILabel()

    init(sourceId: String, sourceName: String) {
        self.sourceId = sourceId
        self.sourceName = sourceName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.sourceName
        self.view.backgroundColor = .systemBackground

        self.textView.delegate = self
        self.textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        self.textView.autocapitalizationType = .none
        self.textView.autocorrectionType = .no
        self.textView.smartQuotesType = .no
        self.textView.smartDashesType = .no
        self.textView.smartInsertDeleteType = .no
        self.textView.keyboardDismissMode = .interactive
        self.textView.text = MediaEngineStore.shared.rawManifest(id: self.sourceId) ?? "# Couldn't load this source's manifest."
        self.textView.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.textView)

        self.errorLabel.font = .systemFont(ofSize: 12)
        self.errorLabel.textColor = .systemRed
        self.errorLabel.numberOfLines = 0
        self.errorLabel.isHidden = true
        self.errorLabel.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.errorLabel)

        NSLayoutConstraint.activate([
            self.textView.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
            self.textView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.textView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            self.textView.bottomAnchor.constraint(equalTo: self.errorLabel.topAnchor, constant: -4),

            self.errorLabel.leadingAnchor.constraint(equalTo: self.view.leadingAnchor, constant: 16),
            self.errorLabel.trailingAnchor.constraint(equalTo: self.view.trailingAnchor, constant: -16),
            self.errorLabel.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])

        self.navigationItem.rightBarButtonItems = [self.saveButton, self.exportButton]
        self.saveButton.isEnabled = false
    }

    func textViewDidChange(_ textView: UITextView) {
        self.saveButton.isEnabled = true
        self.errorLabel.isHidden = true
    }

    @objc private func saveManifest() {
        do {
            try MediaEngineStore.shared.updateManifest(id: self.sourceId, rawManifest: self.textView.text)
            self.textView.resignFirstResponder()
            self.saveButton.isEnabled = false
            self.errorLabel.isHidden = true
        } catch {
            self.errorLabel.text = error.localizedDescription
            self.errorLabel.isHidden = false
        }
    }

    private func exportManifest() {
        let safeName = self.sourceName.isEmpty ? self.sourceId : self.sourceName
        let fileName = safeName.replacingOccurrences(of: "/", with: "-") + ".yaml"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try self.textView.text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            self.errorLabel.text = "Couldn't prepare the file to export: \(error.localizedDescription)"
            self.errorLabel.isHidden = false
            return
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.barButtonItem = self.exportButton
        }
        present(activity, animated: true)
    }
}