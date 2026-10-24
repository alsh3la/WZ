//
//  PreviewError.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  StremioPreviewViewController.swift
//  Addon Playground — Stremio-style preview
//
//  Browse a finished recipe (or a deployed / `wrangler dev` Worker) the way Stremio shows an addon:
//    Board     poster grid, search, infinite scroll   (catalog / search roles)
//    Detail    poster, background, genres, description, season picker + episodes   (meta role)
//    Streams   the list a player would get for a movie / episode   (streams role)
//
//  Sources:
//    RecipeSource   runs the recipe with the interpreter (offline fixtures in the editor, live from Saved Recipes)
//    WorkerSource   talks to the Worker over HTTP: manifest, /catalog, /meta, /stream — exactly what Stremio requests
//
//  Patch notes (meta-only addons, e.g. a recipe with a single `meta` step):
//    • Board: an addon with no catalog/search role has nothing to list. The preview now says so and offers
//      “Open item by URL…” (⋯ menu) so the meta / streams roles can still be tested.
//    • Worker meta: the Worker answers 200 with a placeholder meta + `error` when the site can't be fetched
//      (Cloudflare challenge, timeout…). That error used to be swallowed; it is now shown.
//    • Worker HTTP errors now show the body's `error` text instead of a bare status code.
//    • “Edit rules…” (board ⋯ menu, sliders button on details / streams): edit URLs, selectors, fields, filters,
//      User-Agent, web-view loading… while previewing; the screen reloads when the sheet closes (StremioRulesEditor.swift).
//    • The manifest's `resources` list decides what the preview asks for (no /stream call for a meta-only addon).
//

import UIKit
import AVKit

// MARK: - Source

struct PreviewError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

@MainActor
protocol StremioPreviewSource: AnyObject {
    var name: String { get }
    var type: String { get }
    var supportsSearch: Bool { get }
    /// False when the addon has neither a catalog nor a search role: the board has nothing to list.
    var canBrowse: Bool { get }
    /// Images may need the site's Referer / User-Agent.
    var referer: String? { get }
    var userAgent: String? { get }
    func catalog(search: String?, skip: Int) async throws -> [PGCatalogItem]
    func meta(id: String) async throws -> MetaItem
    func streams(id: String, season: Int?, episode: Int?) async throws -> [StreamItem]
    /// The item id this source uses for a page URL (recipes use the URL itself; Workers use prefix + base64url).
    func itemID(forURL url: String) -> String
}

/// "<metaId>:<season>:<episode>" → parts, split from the END so a base id containing ":" survives (same rule as the Worker).
func splitVideoID(_ raw: String) -> (base: String, season: Int?, episode: Int?) {
    guard let last = raw.lastIndex(of: ":"), last > raw.startIndex,
          let prev = raw[..<last].lastIndex(of: ":"), prev > raw.startIndex,
          let e = Int(raw[raw.index(after: last)...]),
          let s = Int(raw[raw.index(after: prev)..<last]) else { return (raw, nil, nil) }
    return (String(raw[..<prev]), s, e)
}

// MARK: Recipe

@MainActor
final class RecipeSource: StremioPreviewSource {
    /// Runs one role against the recipe as it is NOW (the rules editor can change it while the preview is open).
    typealias Runner = (Recipe, StepRole, [String: String]) async throws -> RoleResult

    private(set) var recipe: Recipe
    private let runner: Runner
    private let onChange: ((Recipe) -> Void)?
    let name: String
    var pageSize: Int { max(1, recipe.pageSize ?? 20) }

    init(recipe: Recipe, label: String, onChange: ((Recipe) -> Void)? = nil, runner: @escaping Runner) {
        self.recipe = recipe
        self.name = label
        self.onChange = onChange
        self.runner = runner
    }

    /// Rules edited from the preview: keep them here and hand them to the owner (editor model / store).
    func apply(_ new: Recipe) {
        recipe = new
        onChange?(new)
    }

    var type: String { recipe.contentType.isEmpty ? "movie" : recipe.contentType }
    var supportsSearch: Bool { recipe.steps.contains { $0.role == .search } }
    private var hasCatalog: Bool { recipe.steps.contains { $0.role == .catalog } }
    var canBrowse: Bool { hasCatalog || supportsSearch }
    var referer: String? { recipe.baseURL }
    var userAgent: String? { recipe.userAgent }

    func itemID(forURL url: String) -> String { url }

    func catalog(search: String?, skip: Int) async throws -> [PGCatalogItem] {
        var inputs = ["skip": String(skip), "page": String(skip / pageSize + 1)]
        var role = StepRole.catalog
        if let q = search, !q.isEmpty, supportsSearch {
            role = .search
            inputs["query"] = q
        } else if !hasCatalog {
            if supportsSearch { throw PreviewError(message: "This recipe is search-only. Type something in the search field.") }
            return []
        }
        return try await runner(recipe, role, inputs).catalog
    }

    func meta(id: String) async throws -> MetaItem {
        let result = try await runner(recipe, .meta, ["id": id])
        guard let meta = result.meta(id: id) else {
            throw PreviewError(message: "The meta step found no “name” value, so the addon would answer with a fallback title.")
        }
        return meta
    }

    func streams(id: String, season: Int?, episode: Int?) async throws -> [StreamItem] {
        var inputs = ["id": id]
        if let season { inputs["season"] = String(season) }
        if let episode { inputs["episode"] = String(episode) }
        return try await runner(recipe, .streams, inputs).streams
    }
}

// MARK: Worker

@MainActor
final class WorkerSource: StremioPreviewSource {
    private let base: String
    private let catalogID: String
    private let idPrefix: String
    /// Resource names from the manifest (`catalog`, `meta`, `stream`); nil when the manifest doesn't say.
    private let resources: Set<String>?
    private let searchRequired: Bool
    let name: String
    let type: String
    let supportsSearch: Bool
    var referer: String? { nil }
    var userAgent: String? { nil }

    var canBrowse: Bool { resources?.contains("catalog") ?? true }

    private init(base: String, name: String, type: String, catalogID: String, supportsSearch: Bool,
                 searchRequired: Bool, idPrefix: String, resources: Set<String>?) {
        self.base = base; self.name = name; self.type = type
        self.catalogID = catalogID; self.supportsSearch = supportsSearch
        self.searchRequired = searchRequired; self.idPrefix = idPrefix; self.resources = resources
    }

    /// `http://192.168.1.5:8787`, `https://x.workers.dev` or a full `…/manifest.json` link.
    static func connect(_ raw: String) async throws -> WorkerSource {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw PreviewError(message: "Enter the Worker URL.") }
        if !text.contains("://") { text = "https://" + text }
        if text.hasSuffix("/manifest.json") { text = String(text.dropLast("/manifest.json".count)) }
        while text.hasSuffix("/") { text.removeLast() }

        let root = try await getJSON(text + "/manifest.json")
        guard let types = root["types"] as? [String], let type = types.first else {
            throw PreviewError(message: "That doesn't look like a Stremio manifest.")
        }
        // A meta-only addon may declare no catalog at all, or a catalog it can't serve: neither is a connection failure.
        let catalog = (root["catalogs"] as? [[String: Any]])?.first
        let extra = (catalog?["extra"] as? [[String: Any]]) ?? []
        let extraNames = extra.compactMap { $0["name"] as? String }
        let searchRequired = extra.contains { ($0["name"] as? String) == "search" && ($0["isRequired"] as? Bool) == true }

        // `resources` entries are either "meta" or { "name": "meta", … }.
        let resources: Set<String>? = (root["resources"] as? [Any]).map { list in
            Set(list.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) })
        }
        let prefix = (root["idPrefixes"] as? [String])?.first ?? ""

        return WorkerSource(base: text, name: (root["name"] as? String).map { "Worker · " + $0 } ?? "Worker",
                            type: type, catalogID: (catalog?["id"] as? String) ?? "", supportsSearch: extraNames.contains("search"),
                            searchRequired: searchRequired, idPrefix: prefix, resources: resources)
    }

    private static func getJSON(_ urlString: String) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw PreviewError(message: "Bad URL: \(urlString)") }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let detail = (body?["error"] as? String).map { "\($0)\n" } ?? ""
            throw PreviewError(message: "\(detail)HTTP \(http.statusCode) from \(url.path)")
        }
        guard let obj = body else {
            throw PreviewError(message: "The Worker did not return a JSON object.")
        }
        return obj
    }

    private func get(_ path: String) async throws -> [String: Any] { try await Self.getJSON(base + path) }

    private static let valueAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Same encoding as the Worker's `toId`: prefix + base64url(UTF-8 of the page URL).
    func itemID(forURL url: String) -> String {
        let b64 = Data(url.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return idPrefix + b64
    }

    func catalog(search: String?, skip: Int) async throws -> [PGCatalogItem] {
        if !canBrowse {
            throw PreviewError(message: "This addon's manifest lists no catalog resource (it serves: \((resources ?? []).sorted().joined(separator: ", "))).")
        }
        let hasQuery = !(search ?? "").isEmpty
        if searchRequired && !hasQuery {
            throw PreviewError(message: "This catalog only answers searches. Type something in the search field.")
        }
        var extra: [String] = []
        if skip > 0 { extra.append("skip=\(skip)") }
        if let q = search, !q.isEmpty, supportsSearch {
            extra.append("search=" + (q.addingPercentEncoding(withAllowedCharacters: Self.valueAllowed) ?? q))
        }
        let tail = extra.isEmpty ? "" : "/" + extra.joined(separator: "&")
        let json = try await get("/catalog/\(type)/\(catalogID)\(tail).json")
        let metas = (json["metas"] as? [[String: Any]]) ?? []
        if metas.isEmpty, let error = json["error"] as? String { throw PreviewError(message: error) }
        return metas.compactMap { m in
            guard let id = m["id"] as? String, let name = m["name"] as? String else { return nil }
            return PGCatalogItem(id: id, type: (m["type"] as? String) ?? type, name: name,
                                 poster: m["poster"] as? String, year: m["releaseInfo"] as? String, url: nil)
        }
    }

    func meta(id: String) async throws -> MetaItem {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: Self.valueAllowed) ?? id
        let json = try await get("/meta/\(type)/\(encoded).json")
        // On any failure the Worker still answers 200 with a placeholder meta (the title cut from the URL) plus `error`,
        // so Stremio shows the item instead of "No metadata found". Hiding that here made a blocked site look like
        // an empty series — show the real reason instead.
        if let error = json["error"] as? String {
            var message = "The Worker could not load this item and answered with a placeholder.\n\n\(error)"
            if error.contains("HTTP 403") || error.contains("HTTP 503") || error.contains("HTTP 429") {
                message += "\n\nThe site is most likely refusing Cloudflare's servers (bot challenge). Give the Worker a COOKIE secret "
                    + "(wrangler secret put COOKIE), or preview the recipe in-app, where the request goes out from this device."
            }
            throw PreviewError(message: message)
        }
        guard let m = json["meta"] as? [String: Any], let name = m["name"] as? String else {
            throw PreviewError(message: "The Worker returned no meta.")
        }
        let videos = (m["videos"] as? [[String: Any]]) ?? []
        let episodes = videos.enumerated().compactMap { i, v -> EpisodeItem? in
            guard let vid = v["id"] as? String else { return nil }
            return EpisodeItem(id: vid, season: (v["season"] as? Int) ?? 1, episode: (v["episode"] as? Int) ?? i + 1,
                               title: (v["title"] as? String) ?? (v["name"] as? String))
        }
        return MetaItem(id: (m["id"] as? String) ?? id, type: (m["type"] as? String) ?? type, name: name,
                        poster: m["poster"] as? String, background: m["background"] as? String,
                        description: m["description"] as? String, releaseInfo: m["releaseInfo"] as? String,
                        genres: (m["genres"] as? [String]) ?? [], episodes: episodes)
    }

    func streams(id: String, season: Int?, episode: Int?) async throws -> [StreamItem] {
        if let resources, !resources.contains("stream") {
            throw PreviewError(message: "This addon serves no streams (its manifest lists: \(resources.sorted().joined(separator: ", "))). "
                               + "Add a streams step to the recipe to get a source list.")
        }
        // The Worker reads the season/episode from the id suffix, like Stremio sends it.
        let full = (season != nil && episode != nil) ? "\(id):\(season!):\(episode!)" : id
        let encoded = full.addingPercentEncoding(withAllowedCharacters: Self.valueAllowed) ?? full
        let json = try await get("/stream/\(type)/\(encoded).json")
        let list = (json["streams"] as? [[String: Any]]) ?? []
        if list.isEmpty, let error = json["error"] as? String { throw PreviewError(message: error) }
        return list.compactMap { s in
            guard let url = s["url"] as? String else { return nil }
            let hints = s["behaviorHints"] as? [String: Any]
            let headers = ((hints?["proxyHeaders"] as? [String: Any])?["request"] as? [String: String]) ?? [:]
            return StreamItem(url: url, title: s["title"] as? String, name: s["name"] as? String, quality: nil, headers: headers)
        }
    }
}

enum StremioPreview {

    /// Saved recipe: real requests.
    @MainActor
    static func liveSource(for recipe: Recipe) -> StremioPreviewSource {
        // Rules edited in the preview are saved back to the recipe, so a fix sticks.
        RecipeSource(recipe: recipe, label: "Recipe (live)", onChange: { PlaygroundStore.shared.save($0) }) { current, role, inputs in
            let interpreter = RecipeInterpreter(recipe: current, transport: TransportFactory.make(for: current))
            return try await interpreter.run(role: role, inputs: (current.healthSamples ?? [:]).merging(inputs) { _, new in new })
        }
    }

    /// Step editor: the model's own transport (recorded responses unless "live" is on).
    @MainActor
    static func editorSource(for model: RecipeEditorModel) -> StremioPreviewSource {
        RecipeSource(recipe: model.recipe, label: model.live ? "Recipe (live)" : "Recipe (offline)",
                     onChange: { [weak model] in model?.replace(recipe: $0) }) { [weak model] _, role, inputs in
            guard let model else { throw PreviewError(message: "The editor was closed.") }
            return try await model.run(role: role, inputs: inputs)
        }
    }

    @MainActor
    static func show(_ source: StremioPreviewSource, from vc: UIViewController) {
        let preview = StremioPreviewViewController(source: source)
        if let nav = vc.navigationController {
            nav.pushViewController(preview, animated: true)
        } else {
            let nav = UINavigationController(rootViewController: preview)
            nav.modalPresentationStyle = .fullScreen
            vc.present(nav, animated: true)
        }
    }
}

// MARK: - Images

@MainActor
final class StremioImageLoader {
    static let shared = StremioImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    func image(_ urlString: String, referer: String?, userAgent: String?) async -> UIImage? {
        if let hit = cache.object(forKey: urlString as NSString) { return hit }
        if let running = inflight[urlString] { return await running.value }
        let task = Task { () -> UIImage? in
            let fixed = urlString.hasPrefix("//") ? "https:" + urlString : urlString
            guard let url = URL(string: fixed) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 20)
            if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
            if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
            guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
            return UIImage(data: data)
        }
        inflight[urlString] = task
        let image = await task.value
        inflight[urlString] = nil
        if let image { cache.setObject(image, forKey: urlString as NSString) }
        return image
    }
}

// MARK: - Board

private final class StremioPosterCell: UICollectionViewCell {
    static let reuseID = "poster"
    private let imageView = UIImageView()
    private let initial = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    var token: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        initial.font = .systemFont(ofSize: 34, weight: .bold)
        initial.textAlignment = .center
        initial.translatesAutoresizingMaskIntoConstraints = false
        imageView.addSubview(initial)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.numberOfLines = 2
        subtitleLabel.font = .systemFont(ofSize: 11)

        let stack = UIStackView(arrangedSubviews: [imageView, titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: 1.5),
            initial.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: imageView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor
    func configure(_ item: PGCatalogItem, theme: InspectorTheme, source: StremioPreviewSource) {
        imageView.backgroundColor = theme.raised
        imageView.image = nil
        initial.text = String(item.name.prefix(1)).uppercased()
        initial.textColor = theme.secondaryText
        initial.isHidden = false
        titleLabel.text = item.name
        titleLabel.textColor = theme.text
        subtitleLabel.text = item.year
        subtitleLabel.textColor = theme.secondaryText
        token = item.poster
        guard let poster = item.poster, !poster.isEmpty else { return }
        Task { @MainActor [weak self] in
            let image = await StremioImageLoader.shared.image(poster, referer: source.referer, userAgent: source.userAgent)
            guard let self, self.token == poster, let image else { return }
            self.imageView.image = image
            self.initial.isHidden = true
        }
    }
}

@MainActor
final class StremioPreviewViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UISearchBarDelegate {

    private static let workerKey = "stremio.preview.workerURL"

    private var source: StremioPreviewSource
    private let recipeSource: StremioPreviewSource
    private var workerSource: WorkerSource?
    private let theme = InspectorTheme.current

    private var items: [PGCatalogItem] = []
    private var seen = Set<String>()
    private var query = ""
    private var loading = false
    private var ended = false
    private var generation = 0

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())

    init(source: StremioPreviewSource) {
        self.source = source
        self.recipeSource = source
        super.init(nibName: nil, bundle: nil)
        title = source.name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 0 = automatic (about one poster per 125 pt, at least 3). Pinch to change.
    private var columns = 0

    private func autoColumns(width: CGFloat) -> Int { max(3, Int(width / 125)) }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            let width = environment.container.effectiveContentSize.width
            let requested = self?.columns ?? 0
            let columns = requested > 0 ? requested : max(3, Int(width / 125))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1.0 / CGFloat(columns)), heightDimension: .estimated(230)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(230)),
                                                           repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(12)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 14
            section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 24, trailing: 14)
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        collection.backgroundColor = .clear
        collection.dataSource = self
        collection.delegate = self
        collection.keyboardDismissMode = .onDrag
        collection.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self, weak refresh] _ in
            self?.load(reset: true)
            refresh?.endRefreshing()
        }, for: .valueChanged)
        collection.refreshControl = refresh
        collection.register(StremioPosterCell.self, forCellWithReuseIdentifier: StremioPosterCell.reuseID)
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = theme.secondaryText
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = theme.secondaryText
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            collection.topAnchor.constraint(equalTo: view.topAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        rebuildMenu()
        configureSearch()
        load(reset: true)
    }

    /// Pinch in = zoom out (more, smaller posters); pinch out = fewer, bigger ones.
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .ended else { return }
        let current = columns > 0 ? columns : autoColumns(width: collection.bounds.width)
        columns = min(8, max(2, g.scale < 1 ? current + 1 : current - 1))
        collection.collectionViewLayout.invalidateLayout()
    }

    private func configureSearch() {
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.delegate = self
        search.searchBar.placeholder = "Search \(source.name)"
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = (source.supportsSearch && source.canBrowse) ? search : nil
        navigationItem.hidesSearchBarWhenScrolling = false
    }

    // MARK: Source switching

    private func rebuildMenu() {
        let recipe = UIAction(title: recipeSource.name, image: UIImage(systemName: "doc.text"),
                              state: source === recipeSource ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.use(self.recipeSource)
        }
        var children: [UIMenuElement] = [recipe]
        if let worker = workerSource {
            children.append(UIAction(title: worker.name, image: UIImage(systemName: "shippingbox"),
                                     state: source === worker ? .on : .off) { [weak self] _ in self?.use(worker) })
        }
        if source is RecipeSource {
            children.append(UIAction(title: "Edit rules…", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                guard let self else { return }
                StremioRules.present(from: self, source: self.source, roles: StremioRules.boardRoles) { [weak self] in self?.load(reset: true) }
            })
        }
        children.append(UIAction(title: "Open item by URL…", image: UIImage(systemName: "link.badge.plus")) { [weak self] _ in self?.askItemURL() })
        children.append(UIAction(title: "Worker URL…", image: UIImage(systemName: "link")) { [weak self] _ in self?.askWorkerURL() })
        children.append(UIAction(title: "Reload", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.load(reset: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "ellipsis.circle"),
                                                            primaryAction: nil, menu: UIMenu(children: children))
    }

    private func use(_ new: StremioPreviewSource) {
        source = new
        title = new.name
        query = ""
        configureSearch()
        rebuildMenu()
        load(reset: true)
    }

    /// Meta-only addons have no board: open an item straight from its page URL (a series / movie page of the site).
    private func askItemURL() {
        let alert = UIAlertController(title: "Open item by URL",
                                      message: "Paste a series / movie page of the site. The addon's meta step runs on it, the same way it would for a catalog item.",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "https://example.com/series/…"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
            if let clip = UIPasteboard.general.string, clip.lowercased().hasPrefix("http") { field.text = clip }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            self.openItem(urlText: text)
        })
        present(alert, animated: true)
    }

    private func openItem(urlText: String) {
        guard let url = URL(string: urlText), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            InspectorUI.alert("Not a web address", "Enter a full http(s) URL.", from: self)
            return
        }
        let slug = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let name = slug.isEmpty ? (url.host ?? urlText) : slug.replacingOccurrences(of: "-", with: " ")
        let item = PGCatalogItem(id: source.itemID(forURL: urlText), type: source.type, name: name, poster: nil, year: nil, url: urlText)
        navigationController?.pushViewController(StremioDetailViewController(source: source, item: item), animated: true)
    }

    private func askWorkerURL() {
        let alert = UIAlertController(title: "Worker URL",
                                      message: "A deployed Worker, or `wrangler dev` (http://<mac-ip>:8787). Loads /manifest.json, /catalog, /meta and /stream like Stremio does.",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = UserDefaults.standard.string(forKey: Self.workerKey)
            field.placeholder = "https://my-addon.workers.dev"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Connect", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            self.connectWorker(text)
        })
        present(alert, animated: true)
    }

    private func connectWorker(_ text: String) {
        spinner.startAnimating()
        Task { @MainActor in
            do {
                let worker = try await WorkerSource.connect(text)
                UserDefaults.standard.set(text, forKey: Self.workerKey)
                workerSource = worker
                spinner.stopAnimating()
                use(worker)
            } catch {
                spinner.stopAnimating()
                InspectorUI.alert("Can't connect", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, from: self)
            }
        }
    }

    // MARK: Loading

    private func load(reset: Bool) {
        if reset {
            generation += 1
            items = []
            seen = []
            ended = false
            loading = false
            collection.reloadData()
        }
        // No catalog / search role: there is nothing to list, and asking would only produce a misleading empty board.
        guard source.canBrowse else {
            spinner.stopAnimating()
            showStatus("This addon has no catalog or search step, so there is no board to show.\n\n"
                       + "It can still answer meta / stream requests for a known item: open the ⋯ menu ▸ “Open item by URL…” and paste a series or movie page.")
            return
        }
        guard !loading, !ended else { return }
        loading = true
        statusLabel.isHidden = true
        spinner.startAnimating()
        let gen = generation, skip = items.count, q = query, src = source

        Task { @MainActor in
            do {
                let page = try await src.catalog(search: q.isEmpty ? nil : q, skip: skip)
                guard gen == generation else { return }
                let fresh = page.filter { seen.insert($0.id).inserted }
                items += fresh
                if fresh.isEmpty { ended = true }
                collection.reloadData()
                if items.isEmpty { showStatus("Nothing to show.\nCheck the catalog step's list and fields.") }
            } catch {
                guard gen == generation else { return }
                ended = true
                if items.isEmpty { showStatus((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
            }
            loading = false
            spinner.stopAnimating()
        }
    }

    private func showStatus(_ text: String) {
        statusLabel.text = text
        statusLabel.isHidden = false
    }

    // MARK: Search

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        query = searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        searchBar.resignFirstResponder()
        load(reset: true)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        guard !query.isEmpty else { return }
        query = ""
        load(reset: true)
    }

    // MARK: Collection

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: StremioPosterCell.reuseID, for: indexPath)
        (cell as? StremioPosterCell)?.configure(items[indexPath.item], theme: theme, source: source)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= items.count - 6 { load(reset: false) }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        navigationController?.pushViewController(StremioDetailViewController(source: source, item: items[indexPath.item]), animated: true)
    }
}

// MARK: - Detail

@MainActor
final class StremioDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private enum DetailRow {
        case play
        case seasons([Int])
        case episode(EpisodeItem)
        case message(String)
    }

    private let source: StremioPreviewSource
    private let item: PGCatalogItem
    private let theme = InspectorTheme.current
    private var meta: MetaItem?
    private var season = 1
    private var rows: [DetailRow] = []

    private let table = UITableView(frame: .zero, style: .plain)
    private let header = UIView()
    private let backdrop = UIImageView()
    private let poster = UIImageView()
    private let titleLabel = UILabel()
    private let infoLabel = UILabel()
    private let genresLabel = UILabel()
    private let descriptionLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(source: StremioPreviewSource, item: PGCatalogItem) {
        self.source = source
        self.item = item
        super.init(nibName: nil, bundle: nil)
        title = item.name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        navigationItem.largeTitleDisplayMode = .never

        table.backgroundColor = .clear
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.dataSource = self
        table.delegate = self
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        spinner.color = theme.secondaryText
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 80)
        ])

        if source is RecipeSource {
            navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "slider.horizontal.3"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                StremioRules.present(from: self, source: self.source, roles: StremioRules.detailRoles) { [weak self] in self?.load() }
            })
        }
        buildHeader()
        fill(name: item.name, poster: item.poster, background: nil, info: item.year, genres: [], description: nil)
        load()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard table.bounds.width > 0 else { return }
        let size = header.systemLayoutSizeFitting(CGSize(width: table.bounds.width, height: UIView.layoutFittingCompressedSize.height),
                                                  withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        if header.frame.height != size.height || header.frame.width != table.bounds.width {
            header.frame = CGRect(x: 0, y: 0, width: table.bounds.width, height: size.height)
            table.tableHeaderView = header
        }
    }

    // MARK: Header

    private func buildHeader() {
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        backdrop.alpha = 0.28
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(backdrop)

        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 10
        poster.backgroundColor = theme.raised

        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = theme.text
        titleLabel.numberOfLines = 3
        infoLabel.font = .systemFont(ofSize: 13, weight: .medium)
        infoLabel.textColor = theme.secondaryText
        genresLabel.font = .systemFont(ofSize: 12)
        genresLabel.textColor = theme.accent
        genresLabel.numberOfLines = 2

        let texts = UIStackView(arrangedSubviews: [titleLabel, infoLabel, genresLabel])
        texts.axis = .vertical
        texts.spacing = 6
        texts.alignment = .leading

        let top = UIStackView(arrangedSubviews: [poster, texts])
        top.axis = .horizontal
        top.spacing = 14
        top.alignment = .bottom
        poster.translatesAutoresizingMaskIntoConstraints = false

        descriptionLabel.font = .systemFont(ofSize: 14)
        descriptionLabel.textColor = theme.text.withAlphaComponent(0.85)
        descriptionLabel.numberOfLines = 5
        descriptionLabel.isUserInteractionEnabled = true
        descriptionLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleDescription)))

        let content = UIStackView(arrangedSubviews: [top, descriptionLabel])
        content.axis = .vertical
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(content)

        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: header.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            poster.widthAnchor.constraint(equalToConstant: 110),
            poster.heightAnchor.constraint(equalToConstant: 165),
            content.topAnchor.constraint(equalTo: header.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16)
        ])
    }

    @objc private func toggleDescription() {
        descriptionLabel.numberOfLines = descriptionLabel.numberOfLines == 0 ? 5 : 0
        table.tableHeaderView = nil
        view.setNeedsLayout()
    }

    private func fill(name: String, poster url: String?, background: String?, info: String?, genres: [String], description: String?) {
        titleLabel.text = name
        infoLabel.text = info
        infoLabel.isHidden = (info ?? "").isEmpty
        genresLabel.text = genres.joined(separator: " · ")
        genresLabel.isHidden = genres.isEmpty
        descriptionLabel.text = description
        descriptionLabel.isHidden = (description ?? "").isEmpty
        load(image: url, into: poster)
        load(image: background ?? url, into: backdrop)
        view.setNeedsLayout()
    }

    private func load(image urlString: String?, into view: UIImageView) {
        guard let urlString, !urlString.isEmpty else { return }
        let referer = source.referer, agent = source.userAgent
        Task { @MainActor in
            if let image = await StremioImageLoader.shared.image(urlString, referer: referer, userAgent: agent) { view.image = image }
        }
    }

    // MARK: Loading

    private func load() {
        spinner.startAnimating()
        rows = []
        table.reloadData()
        Task { @MainActor in
            do {
                let m = try await source.meta(id: item.id)
                meta = m
                season = Array(Set(m.episodes.map(\.season))).sorted().first ?? 1
                fill(name: m.name, poster: m.poster ?? item.poster, background: m.background,
                     info: [m.releaseInfo, m.type.capitalized].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                     genres: m.genres, description: m.description)
                rebuildRows()
            } catch {
                rows = [.message((error as? LocalizedError)?.errorDescription ?? error.localizedDescription), .play]
                table.reloadData()
            }
            spinner.stopAnimating()
        }
    }

    private func rebuildRows() {
        guard let meta else { return }
        if meta.episodes.isEmpty {
            rows = [.play]
        } else {
            let seasons = Array(Set(meta.episodes.map(\.season))).sorted()
            rows = [.seasons(seasons)]
            rows += meta.episodes.filter { $0.season == season }.sorted { $0.episode < $1.episode }.map { .episode($0) }
        }
        table.reloadData()
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        var c = UIListContentConfiguration.subtitleCell()
        c.textProperties.color = theme.text
        c.secondaryTextProperties.color = theme.secondaryText
        c.textProperties.numberOfLines = 2
        c.imageProperties.tintColor = theme.accent

        switch rows[indexPath.row] {
        case .play:
            c.text = "Show streams"
            c.image = UIImage(systemName: "play.circle.fill")
            cell.accessoryType = .disclosureIndicator
        case .message(let text):
            c.text = text
            c.textProperties.color = theme.error
            c.textProperties.numberOfLines = 0
            c.image = UIImage(systemName: "exclamationmark.triangle.fill")
            c.imageProperties.tintColor = theme.error
            c.secondaryText = "Tap to retry"
            c.secondaryTextProperties.color = theme.secondaryText
        case .seasons(let list):
            c.text = "Episodes"
            c.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
            let button = UIButton(type: .system)
            button.setTitle("Season \(season)  ▾", for: .normal)
            button.tintColor = theme.accent
            button.menu = UIMenu(children: list.map { s in
                UIAction(title: "Season \(s)", state: s == season ? .on : .off) { [weak self] _ in
                    self?.season = s
                    self?.rebuildRows()
                }
            })
            button.showsMenuAsPrimaryAction = true
            button.sizeToFit()
            cell.accessoryView = button
            cell.selectionStyle = .none
        case .episode(let ep):
            c.text = "\(ep.episode). " + (ep.title ?? "Episode \(ep.episode)")
            c.secondaryText = "S\(ep.season) · E\(ep.episode)"
            c.image = UIImage(systemName: "play.rectangle")
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.row] {
        case .play:
            openStreams(title: meta?.name ?? item.name, videoID: item.id)
        case .episode(let ep):
            openStreams(title: "\(meta?.name ?? item.name) · S\(ep.season)E\(ep.episode)", videoID: ep.id)
        case .message:
            load()
        default:
            break
        }
    }

    private func openStreams(title: String, videoID: String) {
        navigationController?.pushViewController(StremioStreamsViewController(source: source, title: title, videoID: videoID), animated: true)
    }
}

// MARK: - Streams

@MainActor
final class StremioStreamsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let source: StremioPreviewSource
    private let videoID: String
    private let theme = InspectorTheme.current
    private var streams: [StreamItem] = []
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()

    init(source: StremioPreviewSource, title: String, videoID: String) {
        self.source = source
        self.videoID = videoID
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        navigationItem.largeTitleDisplayMode = .never
        let refresh = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { [weak self] _ in self?.load() })
        if source is RecipeSource {
            let rules = UIBarButtonItem(image: UIImage(systemName: "slider.horizontal.3"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                StremioRules.present(from: self, source: self.source, roles: StremioRules.streamRoles) { [weak self] in self?.load() }
            })
            navigationItem.rightBarButtonItems = [refresh, rules]
        } else {
            navigationItem.rightBarButtonItem = refresh
        }

        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = theme.secondaryText
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = theme.secondaryText
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        load()
    }

    private func load() {
        statusLabel.isHidden = true
        streams = []
        table.reloadData()
        spinner.startAnimating()
        let parts = splitVideoID(videoID)
        Task { @MainActor in
            do {
                let all = try await source.streams(id: parts.base, season: parts.season, episode: parts.episode)
                streams = all.filter { $0.isDirectMedia } + all.filter { !$0.isDirectMedia }   // playable first
                if streams.isEmpty { show("No streams.\nThe addon would show “No streams found” for this video.") }
            } catch {
                show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            spinner.stopAnimating()
            table.reloadData()
        }
    }

    private func show(_ text: String) {
        statusLabel.text = text
        statusLabel.isHidden = false
    }

    // MARK: Table

    private func play(_ stream: StreamItem) {
        guard let url = URL(string: stream.url) else { return }
        var options: [String: Any] = [:]
        if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url, options: options)))
        let controller = AVPlayerViewController()
        controller.player = player
        present(controller, animated: true) { player.play() }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { streams.count }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        streams.isEmpty ? nil : "\(streams.count) stream(s) · \(streams.filter { $0.isDirectMedia }.count) playable · tap for actions"
    }

    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = theme.secondaryText
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let stream = streams[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = theme.raised
        var c = UIListContentConfiguration.subtitleCell()
        c.text = [stream.name, stream.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        c.textProperties.color = theme.text
        c.textProperties.numberOfLines = 0
        var badges: [String] = [URL(string: stream.url)?.host ?? stream.url]
        if stream.isHLS { badges.append("HLS") }
        else if stream.url.lowercased().contains(".mp4") { badges.append("MP4") }
        else if stream.url.lowercased().contains("embed") || stream.url.lowercased().contains("iframe") { badges.append("embed page — not a media file") }
        if !stream.headers.isEmpty { badges.append("\(stream.headers.count) header(s)") }
        c.secondaryText = badges.joined(separator: " · ")
        c.secondaryTextProperties.color = theme.secondaryText
        c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        c.image = UIImage(systemName: "play.circle.fill")
        c.imageProperties.tintColor = theme.accent
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let stream = streams[indexPath.row]
        let sheet = UIAlertController(title: stream.name ?? stream.title ?? "Stream", message: stream.url, preferredStyle: .actionSheet)
        if stream.isDirectMedia {
            sheet.addAction(UIAlertAction(title: "Play in app", style: .default) { [weak self] _ in self?.play(stream) })
        }
        sheet.addAction(UIAlertAction(title: "Copy URL", style: .default) { _ in UIPasteboard.general.string = stream.url })
        if !stream.headers.isEmpty {
            sheet.addAction(UIAlertAction(title: "Copy as cURL (with headers)", style: .default) { _ in
                let headers = stream.headers.sorted { $0.key < $1.key }.map { "-H '\($0.key): \($0.value)'" }.joined(separator: " ")
                UIPasteboard.general.string = "curl -L \(headers) '\(stream.url)'"
            })
        }
        if let url = URL(string: stream.url) {
            sheet.addAction(UIAlertAction(title: "Open in Safari", style: .default) { _ in UIApplication.shared.open(url) })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = tableView
            pop.sourceRect = tableView.rectForRow(at: indexPath)
        }
        present(sheet, animated: true)
    }
}
// MARK: - Helpers

private extension StreamItem {
    /// A media file a player can open directly (not an embed page).
    var isDirectMedia: Bool {
        let l = url.lowercased()
        return isHLS || l.contains(".mp4") || l.contains(".mpd") || l.contains(".mkv")
    }
}
