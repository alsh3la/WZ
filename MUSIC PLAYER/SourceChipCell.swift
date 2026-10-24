//
//  SourceChipCell.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  EngineTracklists.swift
//  Music Engine UI: cells, tracklists, pinned lists, mini player, engine now playing.
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import MediaPlayer

// MARK: - Cells

/// Source chip — same capsule language as the Play / Shuffle buttons in the
/// Music tab: accent fill when the source is on, card + hairline when off.
final class SourceChipCell: UICollectionViewCell {
    static let id = "SourceChipCell"
    private let label: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 14, weight: .semibold)
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 1
        contentView.addSubview(self.label)
        NSLayoutConstraint.activate([
            self.label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            self.label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = contentView.bounds.height / 2
    }

    func configure(name: String, isEnabled: Bool) {
        self.label.text = name
        self.label.textColor = isEnabled ? .white : LibUI.secondary
        contentView.backgroundColor = isEnabled ? LibUI.accent : LibUI.card
        contentView.layer.borderColor = isEnabled ? UIColor.clear.cgColor : LibUI.stroke.cgColor
    }
}

final class AddSourceChipCell: UICollectionViewCell {
    static let id = "AddSourceChipCell"
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous
        contentView.backgroundColor = LibUI.card
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = LibUI.stroke.cgColor
        let label = UILabel()
        label.text = "+ Add"
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = LibUI.accentSoft
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = contentView.bounds.height / 2
    }
}

/// Shared row: rounded library card, 46pt artwork tile, 16/13pt text, trailing accessory.
class EngineRowCell: UITableViewCell {
    let cardView = UIView()
    let artworkView = UIImageView()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let accessoryIcon = UIImageView()
    private lazy var artworkBinder = EngineArtworkBinder(artworkView)

    static func symbol(_ name: String, size: CGFloat = 17) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        cardView.backgroundColor = LibUI.card
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 1
        cardView.layer.borderColor = LibUI.stroke.cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false

        artworkView.backgroundColor = LibUI.tile
        artworkView.contentMode = .scaleAspectFill
        artworkView.layer.cornerRadius = 12
        artworkView.layer.cornerCurve = .continuous
        artworkView.clipsToBounds = true
        artworkView.tintColor = LibUI.accentSoft
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = LibUI.secondary
        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        accessoryIcon.contentMode = .scaleAspectFit
        accessoryIcon.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(cardView)
        [artworkView, textStack, accessoryIcon].forEach { cardView.addSubview($0) }
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            artworkView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            artworkView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 46),
            artworkView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: accessoryIcon.leadingAnchor, constant: -8),

            accessoryIcon.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            accessoryIcon.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            accessoryIcon.widthAnchor.constraint(equalToConstant: 20),
            accessoryIcon.heightAnchor.constraint(equalToConstant: 20),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        UIView.animate(withDuration: 0.12) { self.cardView.alpha = highlighted ? 0.7 : 1 }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkBinder.cancel()
        cardView.alpha = 1
    }

    func setArtwork(urlString: String?, placeholder: UIImage?) {
        artworkBinder.set(urlString: urlString, placeholder: placeholder)
    }
}

/// Result row for a song — mirrors the Music tab's track row (current track =
/// accent-soft title + animated waveform).
final class EngineTrackCell: EngineRowCell {
    static let id = "EngineTrackCell"

    func configure(track: EngineTrack, isNowPlaying: Bool) {
        titleLabel.text = track.title
        titleLabel.textColor = isNowPlaying ? LibUI.accentSoft : .white
        subtitleLabel.text = track.subtitle ?? track.formattedDuration ?? " "
        accessoryIcon.isHidden = !isNowPlaying
        accessoryIcon.image = Self.symbol("waveform", size: 14)
        accessoryIcon.tintColor = LibUI.accent
        if #available(iOS 17.0, *) {
            accessoryIcon.removeAllSymbolEffects()
            if isNowPlaying && EnginePlayerState.shared.isPlaying {
                accessoryIcon.addSymbolEffect(.variableColor.iterative)
            }
        }
        setArtwork(urlString: track.lowResArtworkUrl ?? track.highResArtworkUrl, placeholder: Self.symbol("music.note"))
    }
}

/// Result row for an album/playlist — same card, with a chevron since it pushes a detail screen.
final class EngineTracklistCell: EngineRowCell {
    static let id = "EngineTracklistCell"

    func configure(tracklist: EngineTracklist) {
        titleLabel.text = tracklist.title
        titleLabel.textColor = .white
        let typeLabel = tracklist.tracklistType == .album ? "Album" : "Playlist"
        let detail = [tracklist.subtitle, tracklist.formattedTrackCount].compactMap { $0 }.joined(separator: " · ")
        subtitleLabel.text = detail.isEmpty ? typeLabel : "\(typeLabel) · \(detail)"
        accessoryIcon.isHidden = false
        accessoryIcon.image = Self.symbol("chevron.right", size: 12)
        accessoryIcon.tintColor = LibUI.secondary.withAlphaComponent(0.6)
        let symbol = tracklist.tracklistType == .album ? "square.stack" : "music.note.list"
        setArtwork(urlString: tracklist.lowResArtworkUrl ?? tracklist.highResArtworkUrl, placeholder: Self.symbol(symbol))
    }
}

// MARK: - Tracklist detail (album/playlist) — mirrors Boppa's album/playlist
// detail screens: header (artwork/title/subtitle) + paginated track list
// driven by list.album/list.playlist, refined once get.album/get.playlist
// resolves with fuller metadata.

final class EngineTracklistViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private var tracklist: EngineTracklist
    private var tracks: [EngineTrack] = []
    private var continuation: [String: Any]?
    private var isLoadingPage = false
    private var loadError: String?
    private var cancellables = Set<AnyCancellable>()

    private let headerView = EngineTracklistHeaderView()
    private lazy var pinButton = UIBarButtonItem(image: pinImage(), style: .plain, target: self, action: #selector(self.togglePin))

    private func pinImage() -> UIImage {
        let name = EnginePinnedTracklistsStore.shared.isPinned(self.tracklist) ? "pin.fill" : "pin"
        return UIImage(systemName: name) ?? UIImage()
    }

    @objc private func togglePin() {
        EnginePinnedTracklistsStore.shared.togglePin(self.tracklist)
        self.pinButton.image = self.pinImage()
    }

    private lazy var tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTrackCell.self, forCellReuseIdentifier: EngineTrackCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let loadingFooter: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color = DS.textMuted
        s.hidesWhenStopped = true
        s.frame = CGRect(x: 0, y: 0, width: 0, height: 44)
        return s
    }()

    init(tracklist: EngineTracklist) {
        self.tracklist = tracklist
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        title = self.tracklist.title
        self.navigationItem.rightBarButtonItem = self.pinButton
        self.tableView.dataSource = self
        self.tableView.delegate = self

        view.addSubview(self.tableView)
        NSLayoutConstraint.activate([
            self.tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        self.headerView.configure(tracklist: self.tracklist)
        self.headerView.onPlayAll = { [weak self] in self?.playAll() }
        self.headerView.onShuffle = { [weak self] in self?.playShuffled() }
        self.layoutHeader()
        self.observePlayerState()

        self.loadMetadata()
        self.loadNextPage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.layoutHeader()
    }

    private func observePlayerState() {
        EnginePlayerState.shared.$currentTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &self.cancellables)
    }

    private func layoutHeader() {
        let width = self.tableView.bounds.width > 0 ? self.tableView.bounds.width : view.bounds.width
        guard width > 0 else { return }
        let target = CGSize(width: width, height: 0)
        let height = self.headerView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        if self.headerView.frame.height != height {
            self.headerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
            self.tableView.tableHeaderView = self.headerView
        }
    }

    private func loadMetadata() {
        Task { [weak self] in
            guard let self else { return }
            guard let fetched = try? await MediaEngineListRunner.shared.fetchMetadata(tracklist: self.tracklist) else { return }
            await MainActor.run {
                self.tracklist = self.tracklist.merging(fetched: fetched)
                self.title = self.tracklist.title
                self.headerView.configure(tracklist: self.tracklist)
                self.layoutHeader()
                EnginePinnedTracklistsStore.shared.refreshIfPinned(self.tracklist)
            }
        }
    }

    private func loadNextPage() {
        guard !self.isLoadingPage else { return }
        self.isLoadingPage = true
        self.tableView.tableFooterView = self.loadingFooter
        self.loadingFooter.startAnimating()

        Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await MediaEngineListRunner.shared.fetchPage(tracklist: self.tracklist, previousResult: self.continuation)
                await MainActor.run {
                    let startIndex = self.tracks.count
                    self.tracks.append(contentsOf: page.tracks)
                    self.continuation = page.continuation
                    self.isLoadingPage = false
                    self.loadingFooter.stopAnimating()
                    self.tableView.tableFooterView = self.continuation == nil ? nil : self.loadingFooter
                    if startIndex == 0 {
                        self.tableView.reloadData()
                    } else {
                        self.tableView.insertRows(at: (startIndex..<self.tracks.count).map { IndexPath(row: $0, section: 0) }, with: .none)
                    }
                }
            } catch {
                await MainActor.run {
                    self.isLoadingPage = false
                    self.loadingFooter.stopAnimating()
                    self.tableView.tableFooterView = nil
                    self.loadError = error.localizedDescription
                    if self.tracks.isEmpty { self.tableView.reloadData() }
                }
            }
        }
    }

    private func playAll() {
        guard let first = self.tracks.first else { return }
        MediaEnginePlaybackRegistry.shared.play(track: first, queue: self.tracks)
    }

    private func playShuffled() {
        let shuffled = self.tracks.shuffled()
        guard let first = shuffled.first else { return }
        MediaEnginePlaybackRegistry.shared.play(track: first, queue: shuffled)
    }

    // MARK: Table

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int {
        self.tracks.isEmpty && self.loadError != nil ? 1 : self.tracks.count
    }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard !self.tracks.isEmpty else {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .clear
            cell.textLabel?.text = self.loadError ?? "No tracks."
            cell.textLabel?.textColor = LibUI.secondary
            cell.textLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            cell.textLabel?.textAlignment = .center
            cell.selectionStyle = .none
            return cell
        }
        let cell = tv.dequeueReusableCell(withIdentifier: EngineTrackCell.id, for: indexPath) as! EngineTrackCell
        let track = self.tracks[indexPath.row]
        cell.configure(track: track, isNowPlaying: EnginePlayerState.shared.currentTrack == track)
        return cell
    }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < self.tracks.count else { return }
        MediaEnginePlaybackRegistry.shared.play(track: self.tracks[indexPath.row], queue: self.tracks)
    }

    func tableView(_ tv: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard self.continuation != nil, !self.isLoadingPage, indexPath.row >= self.tracks.count - 4 else { return }
        self.loadNextPage()
    }
}

// MARK: - Pinned tracklists (fast access)

/// Dedicated screen listing pinned Source albums/playlists, reachable from
/// the pin icon on the Sources tab. Swipe to unpin, tap to open like any
/// other tracklist result.
final class EnginePinnedTracklistsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var pinned: [EngineTracklist] = []
    private var cancellables = Set<AnyCancellable>()

    private lazy var tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTracklistCell.self, forCellReuseIdentifier: EngineTracklistCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let emptyStateLabel: UILabel = {
        let l = UILabel()
        l.text = "Pin an album or playlist from a source to find it here fast."
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.secondary
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Pinned"
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        self.tableView.dataSource = self
        self.tableView.delegate = self

        [self.tableView, self.emptyStateLabel].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            self.tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            self.emptyStateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            self.emptyStateLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
            self.emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 40),
            self.emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -40),
        ])

        self.reload()
        NotificationCenter.default.addObserver(forName: .enginePinnedTracklistsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    private func reload() {
        self.pinned = EnginePinnedTracklistsStore.shared.pinnedTracklists
        self.emptyStateLabel.isHidden = !self.pinned.isEmpty
        self.tableView.reloadData()
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { self.pinned.count }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: EngineTracklistCell.id, for: indexPath) as! EngineTracklistCell
        cell.configure(tracklist: self.pinned[indexPath.row])
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        let detailVC = EngineTracklistViewController(tracklist: self.pinned[indexPath.row])
        navigationController?.pushViewController(detailVC, animated: true)
    }

    func tableView(_ tv: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        EnginePinnedTracklistsStore.shared.unpin(self.pinned[indexPath.row])
    }
}

// MARK: - Tracklist header (artwork + title/subtitle + Play / Shuffle)

final class EngineTracklistHeaderView: UIView {
    var onPlayAll: (() -> Void)?
    var onShuffle: (() -> Void)?

    private let artworkShadow = UIView()
    private let artworkView: UIImageView = {
        let iv = UIImageView()
        iv.backgroundColor = LibUI.tile
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 26
        iv.layer.cornerCurve = .continuous
        iv.layer.borderWidth = 1
        iv.layer.borderColor = UIColor.white.withAlphaComponent(0.1).cgColor
        iv.clipsToBounds = true
        iv.tintColor = LibUI.accentSoft
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = libraryRoundedFont(26, .heavy)
        l.textColor = .white
        l.textAlignment = .center
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.accentSoft
        l.textAlignment = .center
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private lazy var playButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Play"
        cfg.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = LibUI.accent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 22, bottom: 11, trailing: 22)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { c in
            var c = c; c.font = .systemFont(ofSize: 15, weight: .semibold); return c
        }
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.playAllTapped), for: .touchUpInside)
        return b
    }()
    private lazy var shuffleButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Shuffle"
        cfg.image = UIImage(systemName: "shuffle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = LibUI.card
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.background.strokeColor = LibUI.stroke
        cfg.background.strokeWidth = 1
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 22, bottom: 11, trailing: 22)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { c in
            var c = c; c.font = .systemFont(ofSize: 15, weight: .semibold); return c
        }
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.shuffleTapped), for: .touchUpInside)
        return b
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkShadow.translatesAutoresizingMaskIntoConstraints = false
        artworkShadow.layer.shadowColor = UIColor.black.cgColor
        artworkShadow.layer.shadowOpacity = 0.5
        artworkShadow.layer.shadowRadius = 22
        artworkShadow.layer.shadowOffset = CGSize(width: 0, height: 14)
        artworkShadow.addSubview(self.artworkView)

        let buttons = UIStackView(arrangedSubviews: [self.playButton, self.shuffleButton])
        buttons.axis = .horizontal
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        [self.artworkShadow, self.titleLabel, self.subtitleLabel, buttons].forEach { addSubview($0) }
        NSLayoutConstraint.activate([
            self.artworkShadow.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            self.artworkShadow.centerXAnchor.constraint(equalTo: centerXAnchor),
            self.artworkShadow.widthAnchor.constraint(equalToConstant: 184),
            self.artworkShadow.heightAnchor.constraint(equalToConstant: 184),

            self.artworkView.topAnchor.constraint(equalTo: self.artworkShadow.topAnchor),
            self.artworkView.leadingAnchor.constraint(equalTo: self.artworkShadow.leadingAnchor),
            self.artworkView.trailingAnchor.constraint(equalTo: self.artworkShadow.trailingAnchor),
            self.artworkView.bottomAnchor.constraint(equalTo: self.artworkShadow.bottomAnchor),

            self.titleLabel.topAnchor.constraint(equalTo: self.artworkShadow.bottomAnchor, constant: 22),
            self.titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            self.titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            self.subtitleLabel.topAnchor.constraint(equalTo: self.titleLabel.bottomAnchor, constant: 6),
            self.subtitleLabel.leadingAnchor.constraint(equalTo: self.titleLabel.leadingAnchor),
            self.subtitleLabel.trailingAnchor.constraint(equalTo: self.titleLabel.trailingAnchor),

            buttons.topAnchor.constraint(equalTo: self.subtitleLabel.bottomAnchor, constant: 18),
            buttons.centerXAnchor.constraint(equalTo: centerXAnchor),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func playAllTapped() { self.onPlayAll?() }
    @objc private func shuffleTapped() { self.onShuffle?() }

    private lazy var artworkBinder = EngineArtworkBinder(artworkView)

    func configure(tracklist: EngineTracklist) {
        self.titleLabel.text = tracklist.title
        let type = tracklist.tracklistType == .album ? "Album" : "Playlist"
        var parts = [type]
        if let year = tracklist.year { parts.append(String(year)) }
        if let subtitle = tracklist.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let count = tracklist.formattedTrackCount { parts.append(count) }
        self.subtitleLabel.text = parts.joined(separator: " · ")

        let symbol = tracklist.tracklistType == .album ? "square.stack" : "music.note.list"
        let placeholder = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 56, weight: .light))
        self.artworkBinder.set(urlString: tracklist.highResArtworkUrl ?? tracklist.lowResArtworkUrl, placeholder: placeholder)
    }
}

// MARK: - Mini player bar (clone of MusicView.miniPlayer)
// Tap = Now Playing · swipe ← / → = next / previous · swipe down = stop & close · long-press = menu.

final class EngineMiniPlayerBar: UIView, UIContextMenuInteractionDelegate {
    var onTap: (() -> Void)?

    private let artworkView: UIImageView = {
        let iv = UIImageView()
        iv.backgroundColor = LibUI.tile
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 11
        iv.layer.cornerCurve = .continuous
        iv.clipsToBounds = true
        iv.tintColor = LibUI.accentSoft
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()
    private lazy var artworkBinder = EngineArtworkBinder(artworkView)
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15, weight: .semibold)
        l.textColor = .white
        return l
    }()
    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 12)
        l.textColor = LibUI.secondary
        return l
    }()
    private let playPauseButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var fraction: CGFloat = 0
    private var cancellable: AnyCancellable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = LibUI.bar
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = LibUI.stroke.cgColor
        clipsToBounds = true

        let textStack = UIStackView(arrangedSubviews: [self.titleLabel, self.subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        for b in [self.playPauseButton, self.nextButton, self.closeButton] {
            b.tintColor = .white
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        self.playPauseButton.backgroundColor = LibUI.accent
        self.playPauseButton.layer.cornerRadius = 20
        self.nextButton.setImage(UIImage(systemName: "forward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)), for: .normal)
        self.closeButton.tintColor = LibUI.secondary
        self.closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)), for: .normal)
        self.closeButton.accessibilityLabel = "Stop and close player"
        self.playPauseButton.addTarget(self, action: #selector(self.playPauseTapped), for: .touchUpInside)
        self.nextButton.addTarget(self, action: #selector(self.nextTapped), for: .touchUpInside)
        self.closeButton.addTarget(self, action: #selector(self.closeTapped), for: .touchUpInside)

        self.progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        self.progressTrack.layer.cornerRadius = 1.5
        self.progressTrack.clipsToBounds = true
        self.progressFill.backgroundColor = LibUI.accent
        self.progressTrack.addSubview(self.progressFill)

        [self.artworkView, textStack, self.playPauseButton, self.nextButton, self.closeButton, self.progressTrack].forEach { addSubview($0) }

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.barTapped)))
        for dir: UISwipeGestureRecognizer.Direction in [.left, .right, .down] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(self.swiped(_:)))
            swipe.direction = dir
            addGestureRecognizer(swipe)
        }
        addInteraction(UIContextMenuInteraction(delegate: self))

        NSLayoutConstraint.activate([
            self.artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            self.artworkView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -3),
            self.artworkView.widthAnchor.constraint(equalToConstant: 42),
            self.artworkView.heightAnchor.constraint(equalToConstant: 42),

            textStack.leadingAnchor.constraint(equalTo: self.artworkView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: self.artworkView.centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: self.playPauseButton.leadingAnchor, constant: -8),

            self.closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            self.closeButton.centerYAnchor.constraint(equalTo: self.artworkView.centerYAnchor),
            self.closeButton.widthAnchor.constraint(equalToConstant: 26),
            self.closeButton.heightAnchor.constraint(equalToConstant: 40),

            self.nextButton.trailingAnchor.constraint(equalTo: self.closeButton.leadingAnchor),
            self.nextButton.centerYAnchor.constraint(equalTo: self.artworkView.centerYAnchor),
            self.nextButton.widthAnchor.constraint(equalToConstant: 32),
            self.nextButton.heightAnchor.constraint(equalToConstant: 40),

            self.playPauseButton.trailingAnchor.constraint(equalTo: self.nextButton.leadingAnchor),
            self.playPauseButton.centerYAnchor.constraint(equalTo: self.artworkView.centerYAnchor),
            self.playPauseButton.widthAnchor.constraint(equalToConstant: 40),
            self.playPauseButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        self.cancellable = EnginePlayerState.shared.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshProgress() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.progressTrack.frame = CGRect(x: 16, y: bounds.height - 9, width: max(bounds.width - 32, 0), height: 3)
        self.progressFill.frame = CGRect(x: 0, y: 0, width: self.progressTrack.bounds.width * self.fraction, height: 3)
    }

    private func refreshProgress() {
        self.fraction = CGFloat(min(max(EnginePlayerState.shared.progressFraction, 0), 1))
        self.setNeedsLayout()
    }

    @objc private func playPauseTapped() { MediaEnginePlaybackRegistry.shared.togglePlayPause() }
    @objc private func nextTapped() { MediaEnginePlaybackRegistry.shared.next() }
    @objc private func closeTapped() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        MediaEnginePlaybackRegistry.shared.stop()
    }
    @objc private func barTapped() { self.onTap?() }
    @objc private func swiped(_ g: UISwipeGestureRecognizer) {
        switch g.direction {
        case .left:  UIImpactFeedbackGenerator(style: .light).impactOccurred(); MediaEnginePlaybackRegistry.shared.next()
        case .right: UIImpactFeedbackGenerator(style: .light).impactOccurred(); MediaEnginePlaybackRegistry.shared.previous()
        case .down:  self.closeTapped()
        default: break
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [
                UIAction(title: "Stop & Close Player", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in
                    MediaEnginePlaybackRegistry.shared.stop()
                },
            ])
        })
    }

    func configure(track: EngineTrack?, isPlaying: Bool) {
        self.titleLabel.text = track?.title ?? "Not Playing"
        self.subtitleLabel.text = track?.subtitle ?? track?.formattedDuration ?? "—"
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        self.playPauseButton.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)), for: .normal)
        self.artworkBinder.set(
            urlString: track?.lowResArtworkUrl ?? track?.highResArtworkUrl,
            placeholder: UIImage(systemName: "music.note", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        )
        self.refreshProgress()
    }
}

// MARK: - Now playing for Engine tracks (clone of MusicNowPlayingView)

private struct EngineArtworkView: View {
    let urlString: String?
    var side: CGFloat
    var corner: CGFloat = 12
    var iconSize: CGFloat = 19

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            .overlay {
                ZStack {
                    LibraryTheme.tile
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: iconSize, weight: .medium))
                            .foregroundColor(LibraryTheme.accentSoft)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .task(id: urlString) {
                guard let urlString else { image = nil; return }
                if let cached = EngineArtworkLoader.shared.cachedImage(for: urlString) {
                    image = cached
                    return
                }
                image = await EngineArtworkLoader.shared.load(urlString)
            }
    }
}

struct EngineNowPlayingView: View {
    @ObservedObject private var state = EnginePlayerState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var art: UIImage?

    private var artworkURL: String? {
        state.currentTrack?.highResArtworkUrl ?? state.currentTrack?.lowResArtworkUrl
    }

    var body: some View {
        GeometryReader { geo in
            let artSide = max(min(geo.size.width - 56, geo.size.height * 0.42), 160)

            ZStack {
                background(size: geo.size)

                VStack(spacing: 0) {
                    topBar.padding(.top, 18)
                    Spacer(minLength: 12)
                    artwork(side: artSide)
                    Spacer(minLength: 22)
                    titleBlock

                    EngineSeekBar(state: state) { MediaEnginePlaybackRegistry.shared.seek(to: $0) }
                        .padding(.top, 22)

                    if let error = state.errorMessage {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundColor(.red.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .padding(.top, 6)
                    }

                    controls.padding(.top, 14)
                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 28)
            }
        }
        .task(id: artworkURL) {
            guard let artworkURL else { art = nil; return }
            if let cached = EngineArtworkLoader.shared.cachedImage(for: artworkURL) {
                art = cached
                return
            }
            art = await EngineArtworkLoader.shared.load(artworkURL)
        }
        .preferredColorScheme(.dark)
    }

    private func background(size: CGSize) -> some View {
        ZStack {
            LibraryBackground()
            if let art {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 80)
                    .saturation(1.3)
                    .brightness(-0.25)
                    .opacity(0.55)
                    .clipped()
            }
            LinearGradient(
                colors: [Color.black.opacity(0.15), Color.black.opacity(0.78)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)

            Spacer()
            AppHeaderTheme.eyebrowText("NOW PLAYING")
            Spacer()

            Color.clear.frame(width: 40, height: 40)
        }
    }

    private func artwork(side: CGFloat) -> some View {
        EngineArtworkView(urlString: artworkURL, side: side, corner: 28, iconSize: 80)
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, y: 16)
            .scaleEffect(state.isPlaying ? 1 : 0.9)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: state.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            Text(state.currentTrack?.title ?? "")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)

            if let subtitle = state.currentTrack?.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { MediaEnginePlaybackRegistry.shared.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }

            Button { MediaEnginePlaybackRegistry.shared.togglePlayPause() } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(LibraryTheme.fab))
                    .shadow(color: LibraryTheme.fab.opacity(0.5), radius: 16, y: 4)
                    .frame(maxWidth: .infinity)
            }

            Button { MediaEnginePlaybackRegistry.shared.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .padding(.horizontal, 12)
        .buttonStyle(MusicPressStyle())
    }
}

/// Same capsule scrubber as `MusicSeekBar`, driven by `EnginePlayerState`.
private struct EngineSeekBar: View {
    @ObservedObject var state: EnginePlayerState
    let onSeek: (Double) -> Void
    @State private var scrub: Double?

    private var fraction: Double {
        if let scrub { return scrub }
        return state.duration > 0 ? min(max(state.currentTime / state.duration, 0), 1) : 0
    }

    var body: some View {
        let dragging = scrub != nil
        let shownTime = fraction * state.duration

        VStack(spacing: 8) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Color.white)
                        .frame(width: max(w * fraction, 0))
                }
                .frame(height: dragging ? 10 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in scrub = min(max(v.location.x / w, 0), 1) }
                        .onEnded { v in
                            let f = min(max(v.location.x / w, 0), 1)
                            onSeek(f * state.duration)
                            scrub = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .frame(height: 24)

            HStack {
                Text(musicTime(shownTime))
                Spacer()
                Text("-" + musicTime(max(state.duration - shownTime, 0)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundColor(LibraryTheme.secondary)
        }
    }
}
