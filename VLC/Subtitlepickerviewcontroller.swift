//
//  DS.swift
//  RS Infinity
//
//  Created by RS on 29/04/2026.
//

//
//  SubtitlePickerViewController.swift
//  RS Infinity
//
//  Sheet-based subtitle file browser presented from VLCPlayerViewController.
//  Browses the app sandbox (Documents + any security-scoped bookmarks), filters
//  to recognised subtitle extensions, and returns the chosen URL via delegate.
//

import UIKit
import UniformTypeIdentifiers


protocol SubtitlePickerDelegate: AnyObject {
    /// Called after the sheet dismisses. `url` is nil when the user picks "No Subtitle".
    func subtitlePicker(_ picker: SubtitlePickerViewController, didSelect url: URL?)
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitlePickerViewController
// MARK: ══════════════════════════════════════════════════

final class SubtitlePickerViewController: UIViewController {

    // MARK: Public
    weak var delegate: SubtitlePickerDelegate?

    // MARK: Constants
    static let supportedExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sub", "smi"]

    // MARK: State
    private var currentDirectory: URL
    private var allItems:      [URL] = []   // dirs + subtitle files
    private var filteredItems: [URL] = []

    /// URL of the file currently playing in the player that presented this
    /// sheet. Used by the "Best Match Subtitle" row to build a search query
    /// from the file's own name/year/season/episode. Propagated into any
    /// child pickers pushed via navigateInto(_:).
    private var currentVideoURL: URL?

    /// True while LocalSubtitleMatcher is scanning local storage for the
    /// Best Match row, to prevent the row from being tapped twice.
    private var isBestMatchSearching = false

    private var isSearchActive: Bool {
        searchController.isActive && !(searchController.searchBar.text?.isEmpty ?? true)
    }

    // MARK: UI
    private let tableView        = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)
    private let activity         = UIActivityIndicatorView(style: .medium)

    // Drag-handle pill shown at the very top of the sheet
    private let handlePill: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        v.layer.cornerRadius = 2.5
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    // MARK: Init
    init(startingAt directory: URL? = nil, currentVideoURL: URL? = nil) {
        self.currentDirectory = directory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.currentVideoURL = currentVideoURL
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        setupNavBar()
        setupSearch()
        setupTableView()
        setupSpinner()
        setupSwipeBack()
        loadDirectory()
    }

    // MARK: - Nav bar
    private func setupNavBar() {
        view.backgroundColor = DS.bgPrimary
        navigationItem.title = "Choose Subtitle"

        let cancelBtn = UIBarButtonItem(
            title: "Cancel",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        cancelBtn.tintColor = DS.accent
        navigationItem.leftBarButtonItem = cancelBtn

        // Opaque OLED appearance
        let ap = UINavigationBarAppearance()
        ap.configureWithOpaqueBackground()
        ap.backgroundColor = DS.bgCard
        ap.shadowColor     = DS.border
        ap.titleTextAttributes      = [.foregroundColor: DS.textPrimary,
                                       .font: UIFont.systemFont(ofSize: 16, weight: .semibold)]
        ap.largeTitleTextAttributes = [.foregroundColor: DS.textPrimary]
        navigationController?.navigationBar.standardAppearance   = ap
        navigationController?.navigationBar.scrollEdgeAppearance = ap
        navigationController?.navigationBar.compactAppearance    = ap
        navigationController?.navigationBar.tintColor = DS.accent
    }

    // MARK: - Search
    private func setupSearch() {
        searchController.searchResultsUpdater          = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder         = "Search subtitles…"
        searchController.searchBar.tintColor           = DS.accent
        searchController.searchBar.searchBarStyle      = .minimal
        navigationItem.searchController               = searchController
        navigationItem.hidesSearchBarWhenScrolling    = false
        definesPresentationContext                    = true
    }

    // MARK: - Table view
    private func setupTableView() {
        tableView.backgroundColor      = DS.bgPrimary
        tableView.separatorColor       = DS.border
        tableView.separatorInset       = UIEdgeInsets(top: 0, left: 58, bottom: 0, right: 0)
        tableView.rowHeight            = 62
        tableView.sectionHeaderHeight  = 32
        tableView.register(SPFileCell.self,     forCellReuseIdentifier: SPFileCell.reuseID)
        tableView.register(SPNoSubCell.self,    forCellReuseIdentifier: SPNoSubCell.reuseID)
        tableView.register(SPEmptyCell.self,    forCellReuseIdentifier: SPEmptyCell.reuseID)
        tableView.register(SPDownloadCell.self, forCellReuseIdentifier: SPDownloadCell.reuseID)
        tableView.register(SPBestMatchCell.self, forCellReuseIdentifier: SPBestMatchCell.reuseID)
        tableView.dataSource = self
        tableView.delegate   = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: - Spinner
    private func setupSpinner() {
        activity.color = DS.accent
        activity.hidesWhenStopped = true
        activity.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activity)
        NSLayoutConstraint.activate([
            activity.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    // MARK: - Directory loading
    private func loadDirectory() {
        activity.startAnimating()
        tableView.backgroundView = nil
        allItems      = []
        filteredItems = []
        tableView.reloadData()

        Task {
            let fm   = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            var items: [URL] = []

            if let contents = try? fm.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) {
                for url in contents {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let ext   = url.pathExtension.lowercased()
                    if isDir || Self.supportedExtensions.contains(ext) {
                        items.append(url)
                    }
                }
                // Directories first, then subtitle files — both alpha sorted
                items.sort {
                    let aDir = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let bDir = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if aDir != bDir { return aDir && !bDir }
                    return $0.lastPathComponent
                        .localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
                }
            }

            await MainActor.run {
                self.allItems      = items
                self.filteredItems = items
                self.activity.stopAnimating()
                self.tableView.reloadData()
                self.refreshEmptyState()
            }
        }
    }

    private func refreshEmptyState() {
        // Empty state is rendered as SPEmptyCell in section 1 — no backgroundView needed.
        tableView.backgroundView = nil
    }

    // MARK: - Swipe back
    /// Frees the nav controller's interactive pop gesture from UITableView's pan, so
    /// a right-edge swipe pops child folders. The sheet's own grabber handles root dismiss.
    private func setupSwipeBack() {
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        navigationController?.interactivePopGestureRecognizer?.delegate  = nil
    }

    // MARK: - Navigation & selection
    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    private func navigateInto(_ directory: URL) {
        let child = SubtitlePickerViewController(startingAt: directory, currentVideoURL: currentVideoURL)
        child.delegate = delegate
        child.navigationItem.title = directory.lastPathComponent
        navigationController?.pushViewController(child, animated: true)
    }

    /// Dismiss the entire sheet and fire the delegate on completion.
    private func commit(url: URL?) {
        dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.delegate?.subtitlePicker(self, didSelect: url)
        }
    }

    // MARK: - Best Match — local-first search

    /// Scans local storage for a confident match. Shows a spinner on the
    /// Best Match row while it runs. Local-only — does not call the online
    /// SubDL bridge at all (that path has its own API issues and is
    /// intentionally left untouched/unused by this row).
    private func startBestMatchSearch(videoURL: URL, at indexPath: IndexPath) {
        isBestMatchSearching = true
        let bestMatchCell = tableView.cellForRow(at: indexPath) as? SPBestMatchCell
        bestMatchCell?.spinner.startAnimating()

        let parsed = SubtitleBestMatchQueryBuilder.parse(videoURL)
        let documentsRoot = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        Task {
            let localMatch = await LocalSubtitleMatcher.bestMatch(
                for: parsed,
                roots: [currentDirectory, documentsRoot]
            )

            await MainActor.run {
                self.isBestMatchSearching = false
                bestMatchCell?.spinner.stopAnimating()

                if let localMatch {
                    self.offerLocalBestMatch(localMatch)
                } else {
                    self.showNoLocalMatchAlert()
                }
            }
        }
    }

    /// Lets the user confirm using the confident local match.
    private func offerLocalBestMatch(_ match: LocalSubtitleMatcher.Match) {
        let alert = UIAlertController(
            title: "Local Match Found",
            message: "\"\(match.url.lastPathComponent)\" already looks like a match for this video.",
            preferredStyle: .alert)

        alert.addAction(UIAlertAction(title: "Use This Subtitle", style: .default) { [weak self] _ in
            self?.commit(url: match.url)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.view.tintColor = DS.accent
        present(alert, animated: true)
    }

    /// Shown when nothing in local storage confidently matches the current video.
    private func showNoLocalMatchAlert() {
        let alert = UIAlertController(
            title: "No Local Match",
            message: "No subtitle in local storage looks like a match for this video.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        alert.view.tintColor = DS.accent
        present(alert, animated: true)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: UITableViewDataSource + Delegate
// MARK: ══════════════════════════════════════════════════

extension SubtitlePickerViewController: UITableViewDataSource, UITableViewDelegate {

    // Two sections: 0 = action rows (No Subtitle + Download + Best Match), 1 = file/folder list
    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 3 }   // "No Subtitle" + "Download Subtitle" + "Best Match Subtitle"
        // When empty, return 1 so SPEmptyCell is rendered inside its own section group
        return filteredItems.isEmpty ? 1 : filteredItems.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                return tableView.dequeueReusableCell(withIdentifier: SPNoSubCell.reuseID,
                                                     for: indexPath) as! SPNoSubCell
            case 1:
                return tableView.dequeueReusableCell(withIdentifier: SPDownloadCell.reuseID,
                                                     for: indexPath) as! SPDownloadCell
            default:
                let cell = tableView.dequeueReusableCell(withIdentifier: SPBestMatchCell.reuseID,
                                                         for: indexPath) as! SPBestMatchCell
                cell.configure(fileURL: currentVideoURL)
                return cell
            }
        }
        // Section 1 — empty state placeholder
        if filteredItems.isEmpty {
            return tableView.dequeueReusableCell(withIdentifier: SPEmptyCell.reuseID,
                                                 for: indexPath) as! SPEmptyCell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: SPFileCell.reuseID,
                                                 for: indexPath) as! SPFileCell
        let url   = filteredItems[indexPath.row]
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        cell.configure(url: url, isDirectory: isDir)
        return cell
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == 1, !filteredItems.isEmpty else { return nil }
        return makeSectionHeader(title: "FILES IN THIS FOLDER")
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        // Give the empty-state cell enough room to breathe
        if indexPath.section == 1, filteredItems.isEmpty { return 200 }
        return 62   // standard height for all other rows (both section-0 rows included)
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        // Empty-state cell is non-interactive; all others (including both section-0 rows) are tappable
        !(indexPath.section == 1 && filteredItems.isEmpty)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        // Empty-state cell — no-op
        if indexPath.section == 1, filteredItems.isEmpty { return }

        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                // No Subtitle — disable subtitles
                commit(url: nil)
            case 1:
                // Download Subtitle via SubDL — manual search, blank query
                SubtitleDownloadBridge.present(
                    from: self,
                    movieName: "",
                    language: .arabic,
                    delegate: self
                )
            default:
                // Best Match Subtitle — first search local storage for a file that
                // already matches this exact video (same title/year/SxxExx); only
                // fall back to the online SubDL search if nothing confident is found.
                guard let videoURL = currentVideoURL else {
                    let alert = UIAlertController(
                        title: "No Video Playing",
                        message: "Couldn't detect the currently playing file to search for.",
                        preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    present(alert, animated: true)
                    return
                }
                guard !isBestMatchSearching else { return }
                startBestMatchSearch(videoURL: videoURL, at: indexPath)
            }
            return
        }

        let url   = filteredItems[indexPath.row]
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

        if isDir {
            navigateInto(url)
        } else {
            if let cell = tableView.cellForRow(at: indexPath) as? SPFileCell {
                cell.flashSelection { [weak self] in self?.commit(url: url) }
            } else {
                commit(url: url)
            }
        }
    }

    // MARK: Section header helper
    private func makeSectionHeader(title: String) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear

        let label = UILabel()
        label.text          = title
        label.font          = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor     = DS.textMuted
        label.letterSpacing = 0.8
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: UISearchResultsUpdating
// MARK: ══════════════════════════════════════════════════

extension SubtitlePickerViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let q = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
        filteredItems = q.isEmpty
            ? allItems
            : allItems.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(q) }
        tableView.reloadData()
        refreshEmptyState()
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SubtitlePickerDelegate  — relay from SubtitleDownloadBridge
// MARK: ══════════════════════════════════════════════════

/// When the user downloads a subtitle via SubtitleDownloadBridge, the bridge
/// fires its own delegate (which is `self`). We intercept here, dismiss this
/// picker, and forward the URL to our own delegate so VLCPlayerViewController
/// receives it exactly as if the user had tapped a local file.
extension SubtitlePickerViewController: SubtitlePickerDelegate {
    func subtitlePicker(_ picker: SubtitlePickerViewController, didSelect url: URL?) {
        // The bridge has already dismissed itself; now dismiss the picker sheet
        // (if it is still on-screen) before forwarding.
        if presentingViewController != nil {
            dismiss(animated: true) { [weak self] in
                guard let self else { return }
                self.delegate?.subtitlePicker(self, didSelect: url)
            }
        } else {
            delegate?.subtitlePicker(self, didSelect: url)
        }
    }
}

private extension UILabel {
    var letterSpacing: CGFloat {
        get { 0 }
        set {
            let attr = NSMutableAttributedString(string: text ?? "")
            attr.addAttribute(.kern, value: newValue,
                              range: NSRange(location: 0, length: attr.length))
            attributedText = attr
        }
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SPDownloadCell  — "Download Subtitle" action row
// MARK: ══════════════════════════════════════════════════

final class SPDownloadCell: UITableViewCell {
    static let reuseID = "SPDownloadCell"

    private let iconBg    = UIView()
    private let iconView  = UIImageView()
    private let nameLabel = UILabel()
    private let tagLabel  = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor             = .clear
        contentView.backgroundColor = .clear
        selectionStyle              = .none

        // Selected highlight
        let sel = UIView()
        sel.backgroundColor = DS.accentDim
        selectedBackgroundView = sel

        // Icon background — accent-tinted circle to distinguish from SPNoSubCell
        iconBg.backgroundColor    = DS.accent.withAlphaComponent(0.15)
        iconBg.layer.cornerRadius = 14
        iconBg.layer.borderWidth  = 1
        iconBg.layer.borderColor  = DS.accent.withAlphaComponent(0.3).cgColor
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconBg)

        // Icon
        iconView.image = UIImage(
            systemName: "arrow.down.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        iconView.tintColor   = DS.accent
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        // Name
        nameLabel.text      = "Download Subtitle"
        nameLabel.font      = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = DS.textPrimary
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        // Tag
        tagLabel.text               = "SubDL"
        tagLabel.font               = .systemFont(ofSize: 10, weight: .bold)
        tagLabel.textColor          = DS.accent
        tagLabel.backgroundColor    = DS.accent.withAlphaComponent(0.12)
        tagLabel.layer.cornerRadius = 4
        tagLabel.layer.borderWidth  = 1
        tagLabel.layer.borderColor  = DS.accent.withAlphaComponent(0.3).cgColor
        tagLabel.clipsToBounds      = true
        tagLabel.textAlignment      = .center
        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(tagLabel)

        // Chevron
        let chevron = UIImageView(image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor   = DS.textMuted
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(chevron)

        NSLayoutConstraint.activate([
            iconBg.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconBg.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 40),
            iconBg.heightAnchor.constraint(equalToConstant: 40),

            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 12),
            nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            tagLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            tagLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            tagLabel.widthAnchor.constraint(equalToConstant: 46),
            tagLabel.heightAnchor.constraint(equalToConstant: 18),

            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
        ])
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SPNoSubCell  — "No Subtitle / Disable" row
// MARK: ══════════════════════════════════════════════════

final class SPNoSubCell: UITableViewCell {
    static let reuseID = "SPNoSubCell"

    private let iconBg    = UIView()
    private let iconView  = UIImageView()
    private let nameLabel = UILabel()
    private let tagLabel  = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor              = .clear
        contentView.backgroundColor  = .clear
        selectionStyle               = .none

        // Selected highlight
        let sel = UIView()
        sel.backgroundColor = DS.accentDim
        selectedBackgroundView = sel

        // Icon background circle
        iconBg.backgroundColor    = UIColor(hex: "#2A2A3A")
        iconBg.layer.cornerRadius = 14
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconBg)

        // Icon
        iconView.image       = UIImage(systemName: "captions.bubble.fill",
                                       withConfiguration: UIImage.SymbolConfiguration(
                                           pointSize: 16, weight: .medium))
        iconView.tintColor   = DS.textMuted
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        // Name
        nameLabel.text      = "No Subtitle"
        nameLabel.font      = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = DS.textSecond
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        // Tag
        tagLabel.text              = "DISABLE"
        tagLabel.font              = .systemFont(ofSize: 10, weight: .bold)
        tagLabel.textColor         = DS.textMuted
        tagLabel.backgroundColor   = UIColor(hex: "#2A2A3A")
        tagLabel.layer.cornerRadius = 4
        tagLabel.clipsToBounds     = true
        tagLabel.textAlignment     = .center
        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(tagLabel)

        NSLayoutConstraint.activate([
            iconBg.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconBg.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 40),
            iconBg.heightAnchor.constraint(equalToConstant: 40),

            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 12),
            nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            tagLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            tagLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            tagLabel.widthAnchor.constraint(equalToConstant: 58),
            tagLabel.heightAnchor.constraint(equalToConstant: 18),
        ])
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SPFileCell  — directory or subtitle file row
// MARK: ══════════════════════════════════════════════════

final class SPFileCell: UITableViewCell {
    static let reuseID = "SPFileCell"

    private let iconContainer = UIView()
    private let iconView      = UIImageView()
    private let nameLabel     = UILabel()
    private let detailLabel   = UILabel()
    private let badgeLabel    = UILabel()
    private var gradientLayer: CAGradientLayer?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor             = .clear
        contentView.backgroundColor = .clear
        selectionStyle              = .none
        accessoryType               = .none

        let sel = UIView()
        sel.backgroundColor = DS.accentDim
        selectedBackgroundView = sel

        // Icon container with gradient background (matches OLEDFileCell style)
        iconContainer.layer.cornerRadius = 12
        iconContainer.clipsToBounds      = true
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconContainer)

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor   = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)

        // File name
        nameLabel.font          = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor     = DS.textPrimary
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        // Size / "Folder" secondary text
        detailLabel.font          = .systemFont(ofSize: 12)
        detailLabel.textColor     = DS.textSecond
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(detailLabel)

        // Extension badge
        badgeLabel.font              = .systemFont(ofSize: 9, weight: .bold)
        badgeLabel.textColor         = .white
        badgeLabel.layer.cornerRadius = 3
        badgeLabel.clipsToBounds     = true
        badgeLabel.textAlignment     = .center
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(badgeLabel)

        // Disclosure arrow
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor   = DS.textMuted
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tag = 99   // identify for show/hide
        contentView.addSubview(chevron)

        NSLayoutConstraint.activate([
            iconContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 40),
            iconContainer.heightAnchor.constraint(equalToConstant: 40),

            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            nameLabel.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: contentView.centerYAnchor, constant: -16),
            nameLabel.heightAnchor.constraint(equalToConstant: 19),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

            badgeLabel.leadingAnchor.constraint(equalTo: detailLabel.trailingAnchor, constant: 6),
            badgeLabel.centerYAnchor.constraint(equalTo: detailLabel.centerYAnchor),
            badgeLabel.heightAnchor.constraint(equalToConstant: 14),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),

            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
        ])
    }

    // MARK: Configure
    func configure(url: URL, isDirectory: Bool) {
        nameLabel.text = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        // Chevron: show for folders, hide for files
        contentView.viewWithTag(99)?.isHidden = !isDirectory

        if isDirectory {
            applyGradient(colors: [UIColor.systemOrange.cgColor, UIColor.systemYellow.cgColor])
            iconView.image = UIImage(systemName: "folder.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
            detailLabel.text = "Folder"
            badgeLabel.isHidden = true
        } else {
            applyGradient(colors: [UIColor.systemTeal.cgColor, UIColor.systemCyan.cgColor])
            iconView.image = UIImage(systemName: subtitleIcon(for: ext),
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
            detailLabel.text = fileSizeString(url: url)
            badgeLabel.text            = ext.uppercased()
            badgeLabel.backgroundColor = UIColor.systemTeal.withAlphaComponent(0.28)
            badgeLabel.isHidden        = ext.isEmpty
        }
    }

    // MARK: Flash accent on selection then call back
    func flashSelection(completion: @escaping () -> Void) {
        UIView.animate(withDuration: 0.08, animations: {
            self.contentView.alpha = 0.45
        }) { _ in
            UIView.animate(withDuration: 0.12, animations: {
                self.contentView.alpha = 1
            }) { _ in completion() }
        }
    }

    // MARK: Helpers
    private func subtitleIcon(for ext: String) -> String {
        switch ext {
        case "srt":            return "captions.bubble.fill"
        case "vtt":            return "text.bubble.fill"
        case "ass", "ssa":     return "a.magnify"
        case "sub":            return "text.alignleft"
        default:               return "doc.text.fill"
        }
    }

    private func fileSizeString(url: URL) -> String {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func applyGradient(colors: [CGColor]) {
        gradientLayer?.removeFromSuperlayer()
        let g = CAGradientLayer()
        g.colors      = colors
        g.startPoint  = CGPoint(x: 0, y: 0)
        g.endPoint    = CGPoint(x: 1, y: 1)
        g.cornerRadius = 12
        g.frame       = CGRect(x: 0, y: 0, width: 40, height: 40)
        iconContainer.layer.insertSublayer(g, at: 0)
        gradientLayer = g
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        gradientLayer?.removeFromSuperlayer()
        gradientLayer = nil
        badgeLabel.isHidden = false
        contentView.alpha   = 1
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer?.frame = iconContainer.bounds
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SPEmptyCell  — inline empty-state row in section 1
// MARK: ══════════════════════════════════════════════════

final class SPEmptyCell: UITableViewCell {
    static let reuseID = "SPEmptyCell"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        backgroundColor             = .clear
        contentView.backgroundColor = .clear
        selectionStyle              = .none

        let icon = UIImageView(image: UIImage(systemName: "captions.bubble"))
        icon.tintColor   = DS.textMuted
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text          = "No Subtitle Files"
        title.font          = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor     = DS.textPrimary
        title.textAlignment = .center
        title.translatesAutoresizingMaskIntoConstraints = false

        let body = UILabel()
        body.text          = "Add .srt, .vtt, or .ass files to your\napp storage, or browse a subfolder."
        body.font          = .systemFont(ofSize: 13)
        body.textColor     = DS.textSecond
        body.textAlignment = .center
        body.numberOfLines = 0
        body.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [icon, title, body])
        stack.axis      = .vertical
        stack.alignment = .center
        stack.spacing   = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),

            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -24),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
