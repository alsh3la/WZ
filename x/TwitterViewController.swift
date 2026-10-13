import UIKit

class TwitterViewController: UIViewController {

    /// Which endpoint the search bar currently drives.
    private enum SearchMode: Int, CaseIterable {
        case search = 0
        case userInfo = 1
        case timeline = 2
        case lastTweets = 3

        var title: String {
            switch self {
            case .search: return "Search"
            case .userInfo: return "User Info"
            case .timeline: return "Timeline"
            case .lastTweets: return "Last Tweets"
            }
        }

        var placeholder: String {
            switch self {
            case .search: return "Search tweets (e.g., #Swift)"
            case .userInfo, .timeline, .lastTweets: return "Enter a username (e.g. elonmusk)"
            }
        }

        var emptyMessage: String {
            switch self {
            case .search: return "No results found.\nTry searching for something else!"
            case .timeline: return "No tweets found on this user's timeline."
            case .lastTweets: return "This user has no recent tweets."
            case .userInfo: return ""
            }
        }
    }

    private var currentMode: SearchMode = .search {
        didSet { applyModeChange() }
    }

    private var apiView: ApiView?
    private var client: TwitterAPIClient?

    // The search bar lives in the content area (not navigationItem.titleView)
    // since a UIKit titleView isn't reliably laid out when this controller is
    // hosted inside a SwiftUI NavigationStack destination.
    private let searchBar: UISearchBar = {
        let sb = UISearchBar()
        sb.placeholder = SearchMode.search.placeholder
        sb.searchBarStyle = .minimal
        sb.tintColor = AppTheme.accent
        sb.barStyle = .black
        sb.keyboardAppearance = .dark
        sb.autocapitalizationType = .none
        sb.autocorrectionType = .no
        return sb
    }()

    private let modeControl: UISegmentedControl = {
        let items = SearchMode.allCases.map { $0.title }
        let control = UISegmentedControl(items: items)
        control.selectedSegmentIndex = SearchMode.search.rawValue
        control.selectedSegmentTintColor = AppTheme.accent
        control.backgroundColor = AppTheme.cardAlt
        control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        control.setTitleTextAttributes([.foregroundColor: AppTheme.secondaryText], for: .normal)
        return control
    }()

    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.separatorStyle = .none
        tv.backgroundColor = .clear
        tv.keyboardDismissMode = .onDrag
        return tv
    }()

    private let profileView = UserProfileView()

    private let activityIndicator: UIActivityIndicatorView = {
        let ai = UIActivityIndicatorView(style: .large)
        ai.color = AppTheme.accent
        ai.hidesWhenStopped = true
        return ai
    }()

    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 16)
        l.textColor = AppTheme.secondaryText
        l.textAlignment = .center
        l.numberOfLines = 0
        l.isHidden = true
        return l
    }()

    private var tweets: [Tweet] = []

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Twitter Feed"
        view.backgroundColor = AppTheme.background
        searchBar.delegate = self
        emptyLabel.text = SearchMode.search.emptyMessage

        setupSearchBar()
        setupModeControl()
        setupTableView()
        setupProfileView()
        setupActivityIndicator()
        setupEmptyLabel()
        checkApiKeyStatus()
    }

    // MARK: - Setup Methods

    private func setupSearchBar() {
        view.addSubview(searchBar)
        searchBar.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func setupModeControl() {
        view.addSubview(modeControl)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            modeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])
    }

    private func setupTableView() {
        view.addSubview(tableView)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.delegate = self
        tableView.dataSource = self
        tableView.register(TweetCell.self, forCellReuseIdentifier: TweetCell.identifier)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupProfileView() {
        view.addSubview(profileView)
        profileView.translatesAutoresizingMaskIntoConstraints = false
        profileView.isHidden = true

        NSLayoutConstraint.activate([
            profileView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 10),
            profileView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            profileView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            profileView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupActivityIndicator() {
        view.addSubview(activityIndicator)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: tableView.centerYAnchor)
        ])
    }

    private func setupEmptyLabel() {
        view.addSubview(emptyLabel)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])
    }

    // MARK: - Mode switching

    @objc private func modeChanged() {
        currentMode = SearchMode(rawValue: modeControl.selectedSegmentIndex) ?? .search
    }

    private func applyModeChange() {
        searchBar.placeholder = currentMode.placeholder
        emptyLabel.text = currentMode.emptyMessage
        activityIndicator.stopAnimating()

        switch currentMode {
        case .userInfo:
            tableView.isHidden = true
            emptyLabel.isHidden = true
            profileView.isHidden = false
        case .search, .timeline, .lastTweets:
            profileView.isHidden = true
            tableView.isHidden = false
            tweets.removeAll()
            tableView.reloadData()
            emptyLabel.isHidden = true
        }
    }

    // MARK: - API Key Flow

    private func checkApiKeyStatus() {
        if let savedKey = KeychainManager.loadApiKey(), !savedKey.isEmpty {
            initializeClient(with: savedKey)
        } else {
            showApiSetupView()
        }
    }

    private func showApiSetupView() {
        let apiView = ApiView()
        apiView.delegate = self
        apiView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(apiView)
        NSLayoutConstraint.activate([
            apiView.topAnchor.constraint(equalTo: view.topAnchor),
            apiView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            apiView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            apiView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        self.apiView = apiView
    }

    private func initializeClient(with key: String) {
        client = TwitterAPIClient(apiKey: key)
    }

    // MARK: - Networking

    private func searchTweets(query: String) {
        performTweetListFetch { client in
            try await client.searchTweets(query: query, queryType: "Latest")
        }
    }

    private func fetchTimeline(userName: String) {
        performTweetListFetch { client in
            try await client.getUserTimeline(userName: userName)
        }
    }

    private func fetchLastTweets(userName: String) {
        performTweetListFetch { client in
            try await client.getUserLastTweets(userName: userName)
        }
    }

    /// Shared loading/success/error flow for the three tweet-list endpoints
    /// (search, timeline, last tweets) — they only differ in which call is made.
    private func performTweetListFetch(_ request: @escaping (TwitterAPIClient) async throws -> TweetSearchResponse) {
        guard let client = client else {
            showAlert(message: "API Key missing. Please restart setup.")
            return
        }

        tweets.removeAll()
        tableView.reloadData()
        emptyLabel.isHidden = true
        activityIndicator.startAnimating()

        Task {
            do {
                let response = try await request(client)

                await MainActor.run { [weak self] in
                    self?.activityIndicator.stopAnimating()

                    if let fetchedTweets = response.tweets, !fetchedTweets.isEmpty {
                        self?.tweets = fetchedTweets
                        self?.tableView.reloadData()
                        self?.emptyLabel.isHidden = true
                    } else {
                        self?.emptyLabel.isHidden = false
                    }
                }
            } catch let error as TwitterAPIError {
                await MainActor.run { [weak self] in
                    self?.activityIndicator.stopAnimating()
                    self?.showAlert(message: error.localizedDescription)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.activityIndicator.stopAnimating()
                    self?.showAlert(message: "An unexpected error occurred.")
                }
            }
        }
    }

    private func fetchUserInfo(userName: String) {
        guard let client = client else {
            showAlert(message: "API Key missing. Please restart setup.")
            return
        }

        profileView.showLoading()

        Task {
            do {
                let profile = try await client.getUserInfo(userName: userName)
                await MainActor.run { [weak self] in
                    self?.profileView.configure(with: profile)
                }
            } catch let error as TwitterAPIError {
                await MainActor.run { [weak self] in
                    self?.profileView.showEmpty(message: error.localizedDescription)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.profileView.showEmpty(message: "An unexpected error occurred.")
                }
            }
        }
    }

    private func showAlert(message: String) {
        let alert = UIAlertController(title: "Error", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
        present(alert, animated: true)
    }

    /// Strips a leading "@" so users can type either "elonmusk" or "@elonmusk".
    private func sanitizedUsername(from raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        return trimmed
    }
}

// MARK: - ApiViewDelegate

extension TwitterViewController: ApiViewDelegate {
    func didSaveApiKey(_ key: String) {
        initializeClient(with: key)
        apiView?.removeFromSuperview()
        apiView = nil

        // Trigger a default search upon successful setup.
        searchBar.text = "SwiftLang"
        searchTweets(query: "SwiftLang")
    }
}

// MARK: - SearchBar Delegate

extension TwitterViewController: UISearchBarDelegate {
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        guard let query = searchBar.text, !query.isEmpty else { return }
        searchBar.resignFirstResponder()

        switch currentMode {
        case .search:
            searchTweets(query: query)
        case .userInfo:
            fetchUserInfo(userName: sanitizedUsername(from: query))
        case .timeline:
            fetchTimeline(userName: sanitizedUsername(from: query))
        case .lastTweets:
            fetchLastTweets(userName: sanitizedUsername(from: query))
        }
    }
}

// MARK: - TableView DataSource & Delegate

extension TwitterViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return tweets.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: TweetCell.identifier, for: indexPath) as? TweetCell else {
            return UITableViewCell()
        }
        let tweet = tweets[indexPath.row]
        cell.configure(with: tweet)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        // Could push a detail view controller here
    }
}
