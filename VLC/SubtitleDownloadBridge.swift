//
//  SubtitleDownloadBridge.swift
//  RS Infinity
//
//  Bridge between SubDLClient and SubtitlePickerViewController.
//

import UIKit
import ZIPFoundation

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubtitleDownloadBridge  (namespace + entry point)
// ─────────────────────────────────────────────────────────────────────────────

enum SubtitleDownloadBridge {

    // MARK: Configuration

    /// Persist your SubDL API key once at app launch:
    ///     SubtitleDownloadBridge.apiKey = "YOUR_KEY"
    static var apiKey: String {
        get { UserDefaults.standard.string(forKey: "SubDLAPIKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "SubDLAPIKey") }
    }

    // MARK: Entry Point

    /// Present the subtitle-search sheet.
    ///
    /// - Parameters:
    ///   - presenter:  The view controller from which to present (usually your player VC).
    ///   - movieName:  Pre-fill the search field (pass the currently-playing title).
    ///   - language:   Default language to pre-select (default: `.english`).
    ///   - season:     Pre-fill the Season field and switch to TV mode (optional).
    ///   - episode:    Pre-fill the Episode field (optional, ignored when `season` is nil).
    ///   - delegate:   Receives the downloaded subtitle URL (or nil on cancel).
    static func present(
        from presenter: UIViewController,
        movieName: String = "",
        language: SubDLLanguage = .arabic,
        season: Int? = nil,
        episode: Int? = nil,
        delegate: SubtitlePickerDelegate
    ) {
        let vc = SubtitleSearchSheetViewController(
            apiKey:    apiKey,
            movieName: movieName,
            language:  language,
            season:    season,
            episode:   episode,
            delegate:  delegate
        )
        let nav = UINavigationController(rootViewController: vc)

        // Sheet appearance
        if let sheet = nav.sheetPresentationController {
            sheet.detents                = [.medium(), .large()]
            sheet.prefersGrabberVisible  = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
            sheet.preferredCornerRadius  = 20
        }
        nav.modalPresentationStyle = .pageSheet
        presenter.present(nav, animated: true)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Design Tokens  (mirrors SubtitlePickerViewController.DS)
// ─────────────────────────────────────────────────────────────────────────────

private enum BDS {
    static let bgPrimary   = UIColor(hex: "#0A0A0F")
    static let bgCard      = UIColor(hex: "#111118")
    static let bgElevated  = UIColor(hex: "#16161F")
    static let bgInput     = UIColor(hex: "#1C1C28")
    static let border      = UIColor(hex: "#2A2A3A")
    static let textPrimary = UIColor(hex: "#F0F0FF")
    static let textSecond  = UIColor(hex: "#8888AA")
    static let textMuted   = UIColor(hex: "#444460")
    static let accent      = UIColor(hex: "#7B6FFF")
    static let accentDim   = UIColor(hex: "#7B6FFF").withAlphaComponent(0.12)
    static let success     = UIColor(hex: "#34D399")
    static let danger      = UIColor(hex: "#F87171")
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubtitleSearchSheetViewController
// ─────────────────────────────────────────────────────────────────────────────

/// Step 1: User types (or edits) the movie name and picks a language, then
///         taps "Search" to call the SubDL API.

final class SubtitleSearchSheetViewController: UIViewController {

    // MARK: Injected
    private let apiKey:  String
    private let initialMovieName: String
    private let initialLanguage:  SubDLLanguage
    private let initialSeason:    Int?
    private let initialEpisode:   Int?
    private weak var subtitleDelegate: SubtitlePickerDelegate?

    // MARK: State
    private var selectedLanguage: SubDLLanguage
    private var selectedType: SubDLMediaType = .movie

    // MARK: UI
    private let scrollView   = UIScrollView()
    private let stackView    = UIStackView()

    private let searchIcon: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "magnifyingglass.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .medium)))
        iv.tintColor = BDS.accent
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.text      = "Download Subtitle"
        l.font      = .systemFont(ofSize: 22, weight: .bold)
        l.textColor = BDS.textPrimary
        l.textAlignment = .center
        return l
    }()

    private let subtitleInfoLabel: UILabel = {
        let l = UILabel()
        l.text          = "Search SubDL for subtitles, pick one, and it will be automatically loaded into the player."
        l.font          = .systemFont(ofSize: 13)
        l.textColor     = BDS.textSecond
        l.textAlignment = .center
        l.numberOfLines = 0
        return l
    }()

    private lazy var movieNameField: UITextField = {
        let tf = BridgeTextField(placeholder: "Movie or show name…")
        tf.returnKeyType = .search
        tf.delegate = self
        return tf
    }()

    private lazy var languageButton: UIButton = {
        makeChevronButton(title: selectedLanguage.displayName)
    }()

    private lazy var typeSegment: UISegmentedControl = {
        let sc = UISegmentedControl(items: ["Movie", "TV Show"])
        sc.selectedSegmentIndex = 0
        sc.selectedSegmentTintColor = BDS.accent
        sc.setTitleTextAttributes([.foregroundColor: BDS.textPrimary], for: .selected)
        sc.setTitleTextAttributes([.foregroundColor: BDS.textSecond],  for: .normal)
        sc.backgroundColor = BDS.bgInput
        sc.addTarget(self, action: #selector(typeChanged), for: .valueChanged)
        return sc
    }()

    // Season / Episode — only visible when "TV Show" is selected
    private lazy var seasonEpisodeSectionLabel: UILabel = {
        let l = UILabel()
        l.text      = "SEASON & EPISODE"
        l.font      = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = BDS.textMuted
        l.isHidden  = true
        return l
    }()

    private lazy var seasonField: BridgeTextField = {
        let tf = BridgeTextField(placeholder: "Season  (e.g. 2)")
        tf.keyboardType = .numberPad
        return tf
    }()

    private lazy var episodeField: BridgeTextField = {
        let tf = BridgeTextField(placeholder: "Episode  (e.g. 5)")
        tf.keyboardType = .numberPad
        return tf
    }()

    /// Horizontal row containing seasonField + episodeField side-by-side.
    private lazy var seRow: UIStackView = {
        let row = UIStackView(arrangedSubviews: [seasonField, episodeField])
        row.axis         = .horizontal
        row.spacing      = 12
        row.distribution = .fillEqually
        row.isHidden     = true
        return row
    }()

    private lazy var searchButton: UIButton = {
        let b = UIButton(type: .system)
        b.setTitle("Search Subtitles", for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        b.backgroundColor  = BDS.accent
        b.setTitleColor(.white, for: .normal)
        b.layer.cornerRadius = 14
        b.heightAnchor.constraint(equalToConstant: 52).isActive = true
        b.addTarget(self, action: #selector(searchTapped), for: .touchUpInside)
        return b
    }()

    private let spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color = .white
        s.hidesWhenStopped = true
        return s
    }()

    // MARK: Init
    init(apiKey: String,
         movieName: String,
         language: SubDLLanguage,
         season: Int? = nil,
         episode: Int? = nil,
         delegate: SubtitlePickerDelegate) {
        self.apiKey            = apiKey
        self.initialMovieName  = movieName
        self.initialLanguage   = language
        self.initialSeason     = season
        self.initialEpisode    = episode
        self.selectedLanguage  = language
        // Pre-select TV mode when a season is provided
        self.selectedType      = season != nil ? .tv : .movie
        self.subtitleDelegate  = delegate
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        setupNavBar()
        setupLayout()
        movieNameField.text = initialMovieName

        // Pre-fill season / episode and sync UI when launched with a season
        if let s = initialSeason {
            typeSegment.selectedSegmentIndex = 1     // "TV Show"
            seasonEpisodeSectionLabel.isHidden = false
            seRow.isHidden = false
            seasonField.text = "\(s)"
            if let e = initialEpisode { episodeField.text = "\(e)" }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if initialMovieName.isEmpty {
            movieNameField.becomeFirstResponder()
        }
    }

    // MARK: - Nav Bar
    private func setupNavBar() {
        view.backgroundColor = BDS.bgPrimary
        navigationItem.title = "Find Subtitle"

        let cancel = UIBarButtonItem(title: "Cancel", style: .plain,
                                     target: self, action: #selector(cancelTapped))
        cancel.tintColor = BDS.accent
        navigationItem.leftBarButtonItem = cancel

        let ap = UINavigationBarAppearance()
        ap.configureWithOpaqueBackground()
        ap.backgroundColor    = BDS.bgCard
        ap.shadowColor        = BDS.border
        ap.titleTextAttributes = [.foregroundColor: BDS.textPrimary,
                                   .font: UIFont.systemFont(ofSize: 16, weight: .semibold)]
        navigationController?.navigationBar.standardAppearance   = ap
        navigationController?.navigationBar.scrollEdgeAppearance = ap
        navigationController?.navigationBar.tintColor = BDS.accent
    }

    // MARK: - Layout
    private func setupLayout() {
        scrollView.keyboardDismissMode = .onDrag
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        stackView.axis      = .vertical
        stackView.spacing   = 16
        stackView.alignment = .fill
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 24),
            stackView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -20),
            stackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -32),
            stackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -40),
        ])

        // Hero icon
        let iconRow = UIView()
        iconRow.addSubview(searchIcon)
        NSLayoutConstraint.activate([
            searchIcon.centerXAnchor.constraint(equalTo: iconRow.centerXAnchor),
            searchIcon.topAnchor.constraint(equalTo: iconRow.topAnchor),
            searchIcon.bottomAnchor.constraint(equalTo: iconRow.bottomAnchor),
        ])

        stackView.addArrangedSubview(iconRow)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(subtitleInfoLabel)
        stackView.setCustomSpacing(8, after: titleLabel)
        stackView.setCustomSpacing(28, after: subtitleInfoLabel)

        // Field labels + inputs
        stackView.addArrangedSubview(sectionLabel("MOVIE / SHOW NAME"))
        stackView.addArrangedSubview(movieNameField)
        stackView.setCustomSpacing(6, after: sectionLabel("MOVIE / SHOW NAME"))

        stackView.addArrangedSubview(sectionLabel("MEDIA TYPE"))
        stackView.addArrangedSubview(typeSegment)
        stackView.setCustomSpacing(6, after: sectionLabel("MEDIA TYPE"))

        // Season / Episode — animated show/hide when TV Show is selected
        stackView.addArrangedSubview(seasonEpisodeSectionLabel)
        stackView.addArrangedSubview(seRow)
        stackView.setCustomSpacing(6, after: seasonEpisodeSectionLabel)

        stackView.addArrangedSubview(sectionLabel("LANGUAGE"))
        stackView.addArrangedSubview(languageButton)
        stackView.setCustomSpacing(6, after: sectionLabel("LANGUAGE"))

        stackView.setCustomSpacing(28, after: languageButton)
        stackView.addArrangedSubview(searchButton)
    }

    // MARK: - Actions
    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func typeChanged(_ sender: UISegmentedControl) {
        let isTv = sender.selectedSegmentIndex == 1
        selectedType = isTv ? .tv : .movie

        UIView.animate(withDuration: 0.25) {
            self.seasonEpisodeSectionLabel.isHidden = !isTv
            self.seRow.isHidden = !isTv
            self.stackView.layoutIfNeeded()
        }

        // Clear fields when switching back to Movie so stale values aren't sent
        if !isTv {
            seasonField.text  = nil
            episodeField.text = nil
        }
    }

    @objc private func languageTapped() {
        let sheet = LanguagePickerViewController(selected: selectedLanguage) { [weak self] lang in
            guard let self else { return }
            self.selectedLanguage = lang
            self.languageButton.setTitle("\(lang.displayName)  ▾", for: .normal)
        }
        let nav = UINavigationController(rootViewController: sheet)
        if let ps = nav.sheetPresentationController {
            ps.detents = [.medium()]
            ps.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    @objc private func searchTapped() {
        guard !apiKey.isEmpty else {
            showAlert(title: "API Key Missing",
                      message: "Set your SubDL API key in Settings → Subtitles DL before searching.")
            return
        }
        let name = movieNameField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else {
            shakeField(movieNameField)
            return
        }

        setLoading(true)
        let client = SubDLClient(apiKey: apiKey)

        // Parse season / episode (only relevant for TV; fields are hidden for Movie)
        let season  = Int(seasonField.text?.trimmingCharacters(in: .whitespaces) ?? "")
        let episode = Int(episodeField.text?.trimmingCharacters(in: .whitespaces) ?? "")

        let params  = SubDLSearchParameters(
            filmName:      name,
            type:          selectedType,
            languages:     [selectedLanguage],
            seasonNumber:  selectedType == .tv ? season  : nil,
            episodeNumber: selectedType == .tv ? episode : nil,
            subsPerPage:   30
        )

        Task {
            do {
                let response = try await client.search(params)
                let subtitles = response.subtitles ?? []
                await MainActor.run {
                    self.setLoading(false)
                    if subtitles.isEmpty {
                        self.showAlert(title: "No Subtitles Found",
                                       message: "Try a different title or language.")
                    } else {
                        self.pushResults(subtitles, movieName: name, client: client)
                    }
                }
            } catch {
                await MainActor.run {
                    self.setLoading(false)
                    self.showAlert(title: "Search Failed", message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Navigation
    private func pushResults(_ subtitles: [SubDLSubtitle],
                             movieName: String,
                             client: SubDLClient) {
        let vc = SubtitleResultsViewController(
            subtitles:  subtitles,
            movieName:  movieName,
            client:     client,
            delegate:   subtitleDelegate
        )
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - Helpers
    private func setLoading(_ on: Bool) {
        if on {
            searchButton.setTitle(nil, for: .normal)
            let sv = UIActivityIndicatorView(style: .medium)
            sv.color = .white
            sv.startAnimating()
            sv.tag = 99
            searchButton.addSubview(sv)
            sv.center = CGPoint(x: searchButton.bounds.midX, y: searchButton.bounds.midY)
            sv.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                sv.centerXAnchor.constraint(equalTo: searchButton.centerXAnchor),
                sv.centerYAnchor.constraint(equalTo: searchButton.centerYAnchor),
            ])
        } else {
            searchButton.setTitle("Search Subtitles", for: .normal)
            searchButton.viewWithTag(99)?.removeFromSuperview()
        }
        searchButton.isEnabled = !on
        movieNameField.isEnabled = !on
    }

    private func shakeField(_ field: UIView) {
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values   = [-10, 10, -8, 8, -4, 4, 0]
        anim.duration = 0.35
        field.layer.add(anim, forKey: nil)
        field.layer.borderColor = BDS.danger.cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            field.layer.borderColor = BDS.border.cgColor
        }
    }

    private func showAlert(title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }

    private func makeChevronButton(title: String) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle("\(title)  ▾", for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        b.setTitleColor(BDS.textPrimary, for: .normal)
        b.backgroundColor    = BDS.bgInput
        b.layer.cornerRadius = 12
        b.layer.borderWidth  = 1
        b.layer.borderColor  = BDS.border.cgColor
        b.contentEdgeInsets  = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        b.heightAnchor.constraint(equalToConstant: 48).isActive = true
        b.contentHorizontalAlignment = .left
        b.addTarget(self, action: #selector(languageTapped), for: .touchUpInside)
        return b
    }

    private func sectionLabel(_ text: String) -> UILabel {
        let l = UILabel()
        l.text      = text
        l.font      = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = BDS.textMuted
        return l
    }
}

extension SubtitleSearchSheetViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        searchTapped()
        return true
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubtitleResultsViewController
// ─────────────────────────────────────────────────────────────────────────────

/// Step 2: Shows the list of subtitle results. Tapping one downloads the ZIP,
///         extracts the .srt, saves it to Documents, and fires the delegate.

final class SubtitleResultsViewController: UIViewController,
    UITableViewDataSource, UITableViewDelegate {

    // MARK: Injected
    private let subtitles:  [SubDLSubtitle]
    private let movieName:  String
    private let client:     SubDLClient
    private weak var subtitleDelegate: SubtitlePickerDelegate?

    // MARK: UI
    private let tableView   = UITableView(frame: .zero, style: .insetGrouped)
    private let spinner     = UIActivityIndicatorView(style: .medium)
    private var downloadingIndexPath: IndexPath?

    // MARK: Init
    init(subtitles: [SubDLSubtitle],
         movieName: String,
         client: SubDLClient,
         delegate: SubtitlePickerDelegate?) {
        self.subtitles        = subtitles
        self.movieName        = movieName
        self.client           = client
        self.subtitleDelegate = delegate
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BDS.bgPrimary
        navigationItem.title = "\(subtitles.count) Subtitle\(subtitles.count == 1 ? "" : "s")"

        spinner.color = BDS.accent
        spinner.hidesWhenStopped = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)

        tableView.backgroundColor   = BDS.bgPrimary
        tableView.separatorColor    = BDS.border
        tableView.separatorInset    = UIEdgeInsets(top: 0, left: 62, bottom: 0, right: 0)
        tableView.register(SRResultCell.self, forCellReuseIdentifier: SRResultCell.reuseID)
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

    // MARK: - Table Data Source
    func numberOfSections(in tableView: UITableView) -> Int { 1 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { subtitles.count }

    func tableView(_ tableView: UITableView,
                   viewForHeaderInSection section: Int) -> UIView? {
        let container = UIView(); container.backgroundColor = .clear
        let l = UILabel()
        l.text      = "TAP TO DOWNLOAD & LOAD"
        l.font      = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = BDS.textMuted
        l.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            l.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 36 }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SRResultCell.reuseID,
                                                  for: indexPath) as! SRResultCell
        cell.configure(with: subtitles[indexPath.row])
        if indexPath == downloadingIndexPath { cell.showSpinner() } else { cell.hideSpinner() }
        return cell
    }

    // MARK: - Selection → Download
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard downloadingIndexPath == nil else { return }   // one download at a time

        let subtitle = subtitles[indexPath.row]
        downloadingIndexPath = indexPath
        spinner.startAnimating()

        if let cell = tableView.cellForRow(at: indexPath) as? SRResultCell {
            cell.showSpinner()
        }

        Task {
            do {
                let url = try await downloadAndExtract(subtitle: subtitle, movieName: movieName)
                await MainActor.run {
                    self.finishDownload(at: indexPath, url: url, error: nil)
                }
            } catch {
                await MainActor.run {
                    self.finishDownload(at: indexPath, url: nil, error: error)
                }
            }
        }
    }

    // MARK: - Core: Download ZIP → Extract .srt → Save
    private func downloadAndExtract(subtitle: SubDLSubtitle,
                                    movieName: String) async throws -> URL {
        // 1. Download ZIP data
        let zipData = try await client.downloadSubtitle(subtitle)

        // 2. Extract first .srt (or .vtt / .ass) from ZIP using ZIPFoundation
        //    Route through SubDLFileBridge so all subtitles land in Documents/Subdl/<movieName>/
        let subDir = SubDLFileBridge.subdlFolder(named: movieName)

        // Write ZIP to a temp file so ZIPFoundation can parse it
        let tempZip = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".zip")
        try zipData.write(to: tempZip)
        defer { try? FileManager.default.removeItem(at: tempZip) }

        let archive = try Archive(url: tempZip, accessMode: .read)

        // Priority order: .srt > .vtt > .ass > .ssa > .sub
        let priorityExtensions = ["srt", "vtt", "ass", "ssa", "sub"]
        var bestEntry: Entry? = nil
        var bestPriority = Int.max

        for entry in archive where entry.type == .file {
            let ext = (entry.path as NSString).pathExtension.lowercased()
            if let p = priorityExtensions.firstIndex(of: ext), p < bestPriority {
                bestPriority = p
                bestEntry    = entry
            }
        }

        guard let entry = bestEntry else {
            throw SubDLError.noSubtitlesFound
        }

        // 3. Build a clean destination filename
        let safeName = movieName
            .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: " -_")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespaces)

        let langSuffix = subtitle.lang.map { ".\($0.lowercased())" } ?? ""
        let fileExt    = (entry.path as NSString).pathExtension.lowercased()
        let filename   = "\(safeName)\(langSuffix).\(fileExt)"
        let destURL    = subDir.appendingPathComponent(filename)

        // Remove old file with same name if present
        try? FileManager.default.removeItem(at: destURL)

        // 4. Extract entry directly to destination
        _ = try archive.extract(entry, to: destURL)

        // Notify MyFiles to refresh (mirrors SubDLFileBridge.save behaviour)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        }

        return destURL
    }

    // MARK: - Finish
    private func finishDownload(at indexPath: IndexPath, url: URL?, error: Error?) {
        downloadingIndexPath = nil
        spinner.stopAnimating()
        if let cell = tableView.cellForRow(at: indexPath) as? SRResultCell {
            cell.hideSpinner()
        }

        if let error = error {
            let a = UIAlertController(title: "Download Failed",
                                      message: error.localizedDescription,
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default))
            present(a, animated: true)
            return
        }

        guard let url = url else { return }

        // Dismiss the whole sheet, then fire the delegate — exactly as
        // SubtitlePickerViewController.commit(url:) does.
        //
        // We need a reference to *this* vc for the delegate call, but the
        // delegate expects a SubtitlePickerViewController.  We create a
        // lightweight proxy that satisfies the protocol signature.
        let proxyPicker = SubtitlePickerViewController()
        dismiss(animated: true) { [weak self] in
            self?.subtitleDelegate?.subtitlePicker(proxyPicker, didSelect: url)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SRResultCell  (subtitle result row)
// ─────────────────────────────────────────────────────────────────────────────

final class SRResultCell: UITableViewCell {
    static let reuseID = "SRResultCell"

    private let iconBg    = UIView()
    private let iconIV    = UIImageView()
    private let nameLbl   = UILabel()
    private let metaLbl   = UILabel()
    private let hiBadge   = SRBadge(text: "HI",  color: UIColor(hex: "#818CF8"))
    private let ccBadge   = SRBadge(text: "CC",  color: UIColor(hex: "#34D399"))
    private let langBadge = SRBadge(text: "–",   color: UIColor(hex: "#7B6FFF"))
    private let chevron   = UIImageView()
    private let cellSpinner = UIActivityIndicatorView(style: .medium)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor = BDS.bgCard
        let sel = UIView(); sel.backgroundColor = BDS.bgElevated
        selectedBackgroundView = sel

        // Icon
        iconBg.layer.cornerRadius = 10; iconBg.clipsToBounds = true
        iconBg.backgroundColor    = BDS.accent.withAlphaComponent(0.15)
        iconBg.layer.borderWidth  = 1
        iconBg.layer.borderColor  = BDS.accent.withAlphaComponent(0.3).cgColor
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        iconIV.image = UIImage(systemName: "captions.bubble.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        iconIV.tintColor    = BDS.accent
        iconIV.contentMode  = .scaleAspectFit
        iconIV.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconIV)

        // Labels
        nameLbl.font          = .systemFont(ofSize: 14, weight: .medium)
        nameLbl.textColor     = BDS.textPrimary
        nameLbl.lineBreakMode = .byTruncatingTail

        metaLbl.font      = .systemFont(ofSize: 12)
        metaLbl.textColor = BDS.textSecond

        // Badge + meta row
        let badgeStack = UIStackView(arrangedSubviews: [langBadge, hiBadge, ccBadge])
        badgeStack.axis = .horizontal; badgeStack.spacing = 4

        let metaRow = UIStackView(arrangedSubviews: [metaLbl, badgeStack, UIView()])
        metaRow.axis = .horizontal; metaRow.spacing = 6; metaRow.alignment = .center

        let infoStack = UIStackView(arrangedSubviews: [nameLbl, metaRow])
        infoStack.axis = .vertical; infoStack.spacing = 3

        // Chevron / spinner
        chevron.image = UIImage(systemName: "arrow.down.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        chevron.tintColor = BDS.textSecond

        cellSpinner.color = BDS.accent
        cellSpinner.hidesWhenStopped = true

        let outerStack = UIStackView(arrangedSubviews: [iconBg, infoStack, UIView(), chevron, cellSpinner])
        outerStack.axis = .horizontal; outerStack.spacing = 14; outerStack.alignment = .center
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(outerStack)

        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 36),
            iconBg.heightAnchor.constraint(equalToConstant: 36),
            iconIV.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconIV.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconIV.widthAnchor.constraint(equalToConstant: 18),
            iconIV.heightAnchor.constraint(equalToConstant: 18),
            chevron.widthAnchor.constraint(equalToConstant: 18),
            cellSpinner.widthAnchor.constraint(equalToConstant: 20),
            outerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            outerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            outerStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            outerStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }

    func configure(with sub: SubDLSubtitle) {
        nameLbl.text = sub.name ?? sub.releaseName ?? "Unknown"
        var parts: [String] = []
        if let a = sub.author { parts.append("by \(a)") }
        if let s = sub.season, let e = sub.episode { parts.append("S\(s)E\(e)") }
        metaLbl.text = parts.joined(separator: " · ")

        if let lang = sub.lang {
            langBadge.setTitle(lang.uppercased())
            langBadge.isHidden = false
        } else {
            langBadge.isHidden = true
        }
        hiBadge.isHidden = !(sub.isHi ?? false)
        ccBadge.isHidden = !(sub.isCC ?? false)
    }

    func showSpinner() {
        chevron.isHidden = true
        cellSpinner.startAnimating()
    }

    func hideSpinner() {
        cellSpinner.stopAnimating()
        chevron.isHidden = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hideSpinner()
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SRBadge  (language / HI / CC pill)
// ─────────────────────────────────────────────────────────────────────────────

final class SRBadge: UIView {
    private let label = UILabel()
    private let badgeColor: UIColor

    init(text: String, color: UIColor) {
        self.badgeColor = color
        super.init(frame: .zero)
        backgroundColor      = color.withAlphaComponent(0.15)
        layer.cornerRadius   = 4
        layer.borderWidth    = 1
        layer.borderColor    = color.withAlphaComponent(0.4).cgColor

        label.text      = text
        label.font      = .systemFont(ofSize: 9, weight: .bold)
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ text: String) {
        label.text = text
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - LanguagePickerViewController
// ─────────────────────────────────────────────────────────────────────────────

/// Compact sheet listing every SubDLLanguage. Fires a callback on selection.

final class LanguagePickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let languages  = SubDLLanguage.allCases.sorted { $0.displayName < $1.displayName }
    private var selected:  SubDLLanguage
    private let onSelect:  (SubDLLanguage) -> Void

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init(selected: SubDLLanguage, onSelect: @escaping (SubDLLanguage) -> Void) {
        self.selected = selected
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title    = "Select Language"
        view.backgroundColor    = BDS.bgPrimary
        tableView.backgroundColor = BDS.bgPrimary
        tableView.separatorColor  = BDS.border
        tableView.dataSource      = self
        tableView.delegate        = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cancel = UIBarButtonItem(title: "Cancel", style: .plain,
                                     target: self, action: #selector(cancelTapped))
        cancel.tintColor = BDS.accent
        navigationItem.leftBarButtonItem = cancel

        // Scroll to current selection
        if let idx = languages.firstIndex(of: selected) {
            tableView.scrollToRow(at: IndexPath(row: idx, section: 0),
                                   at: .middle, animated: false)
        }
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { languages.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let lang = languages[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "LangCell")
                ?? UITableViewCell(style: .value1, reuseIdentifier: "LangCell")
        cell.backgroundColor       = BDS.bgCard
        cell.textLabel?.text       = lang.displayName
        cell.textLabel?.textColor  = BDS.textPrimary
        cell.detailTextLabel?.text = lang.rawValue
        cell.detailTextLabel?.textColor = BDS.textSecond
        cell.accessoryType         = lang == selected ? .checkmark : .none
        cell.tintColor             = BDS.accent
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let lang = languages[indexPath.row]
        selected = lang
        tableView.reloadData()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.dismiss(animated: true) { [weak self] in
                self?.onSelect(lang)
            }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - BridgeTextField  (styled text field)
// ─────────────────────────────────────────────────────────────────────────────

private final class BridgeTextField: UITextField {
    init(placeholder: String) {
        super.init(frame: .zero)
        self.placeholder           = placeholder
        self.font                  = .systemFont(ofSize: 15)
        self.textColor             = BDS.textPrimary
        self.backgroundColor       = BDS.bgInput
        self.layer.cornerRadius    = 12
        self.layer.borderWidth     = 1
        self.layer.borderColor     = BDS.border.cgColor
        self.autocorrectionType    = .no
        self.autocapitalizationType = .words
        self.clearButtonMode       = .whileEditing
        self.returnKeyType         = .search
        self.heightAnchor.constraint(equalToConstant: 48).isActive = true

        // Custom placeholder color
        self.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: BDS.textMuted]
        )

        // Left padding
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1))
        self.leftView      = pad
        self.leftViewMode  = .always
        self.rightViewMode = .whileEditing
    }
    required init?(coder: NSCoder) { fatalError() }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubDLLanguage  display name helper
// ─────────────────────────────────────────────────────────────────────────────

extension SubDLLanguage {
    /// Human-readable English name for display in the picker.
    var displayName: String {
        switch self {
        case .english:     return "English"
        case .arabic:      return "Arabic"
        case .chinese:     return "Chinese"
        case .french:      return "French"
        case .german:      return "German"
        case .hindi:       return "Hindi"
        case .italian:     return "Italian"
        case .japanese:    return "Japanese"
        case .korean:      return "Korean"
        case .portuguese:  return "Portuguese"
        case .russian:     return "Russian"
        case .spanish:     return "Spanish"
        case .turkish:     return "Turkish"
        case .dutch:       return "Dutch"
        case .polish:      return "Polish"
        case .swedish:     return "Swedish"
        case .norwegian:   return "Norwegian"
        case .danish:      return "Danish"
        case .finnish:     return "Finnish"
        case .greek:       return "Greek"
        case .hebrew:      return "Hebrew"
        case .czech:       return "Czech"
        case .hungarian:   return "Hungarian"
        case .romanian:    return "Romanian"
        case .thai:        return "Thai"
        case .vietnamese:  return "Vietnamese"
        case .indonesian:  return "Indonesian"
        case .malay:       return "Malay"
        case .persian:     return "Persian"
        case .ukrainian:   return "Ukrainian"
        case .bulgarian:   return "Bulgarian"
        case .croatian:    return "Croatian"
        case .serbian:     return "Serbian"
        case .slovak:      return "Slovak"
        case .slovenian:   return "Slovenian"
        case .catalan:     return "Catalan"
        case .latvian:     return "Latvian"
        case .lithuanian:  return "Lithuanian"
        case .estonian:    return "Estonian"
        case .albanian:    return "Albanian"
        case .bosnian:     return "Bosnian"
        case .macedonian:  return "Macedonian"
        case .belarusian:  return "Belarusian"
        case .azerbaijani: return "Azerbaijani"
        case .georgian:    return "Georgian"
        case .armenian:    return "Armenian"
        case .kazakh:      return "Kazakh"
        case .uzbek:       return "Uzbek"
        case .mongolian:   return "Mongolian"
        case .urdu:        return "Urdu"
        case .bengali:     return "Bengali"
        case .tamil:       return "Tamil"
        case .telugu:      return "Telugu"
        case .swahili:     return "Swahili"
        case .afrikaans:   return "Afrikaans"
        }
    }
}
