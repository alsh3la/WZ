//
//  ReverseImageSearchScreens.swift
//  RS Infinity
//

import UIKit

/// Recent-searches list. Tapping an entry hands it back to the caller so the parent
/// screen can restore it instantly — no re-upload, no re-search, since the matches
/// are already sitting in the entry.
final class SearchHistoryViewController: UITableViewController {

    var onSelect: ((SearchHistoryEntry) -> Void)?

    private let store = SearchHistoryStore.shared
    private var entries: [SearchHistoryEntry] = []

    private let emptyView = ReverseImageSearchViewController.unavailableView(
        systemImage: "clock.arrow.circlepath",
        title: "No Recent Searches",
        message: "Searches you run will show up here so you can jump back to them."
    )

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search History"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "HistoryCell")
        tableView.rowHeight = 76
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Done", style: .done, target: self, action: #selector(doneTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Clear", style: .plain, target: self, action: #selector(clearTapped))
        reload()
    }

    private func reload() {
        entries = store.entries
        tableView.reloadData()
        navigationItem.rightBarButtonItem?.isEnabled = !entries.isEmpty

        emptyView.translatesAutoresizingMaskIntoConstraints = false
        if entries.isEmpty {
            tableView.backgroundView = emptyView
        } else {
            tableView.backgroundView = nil
        }
    }

    @objc private func doneTapped() { dismiss(animated: true) }

    @objc private func clearTapped() {
        let alert = UIAlertController(title: "Clear History?", message: "This removes all recent searches from this device.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            self?.store.clearAll()
            self?.reload()
        })
        present(alert, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "HistoryCell", for: indexPath)
        let entry = entries[indexPath.row]

        var config = UIListContentConfiguration.subtitleCell()
        config.image = entry.thumbnail
        config.imageProperties.maximumSize = CGSize(width: 52, height: 52)
        config.imageProperties.cornerRadius = 8
        config.text = entry.resultCountLabel
        config.secondaryText = "\(entry.provider.displayName) · \(Self.relativeFormatter.localizedString(for: entry.date, relativeTo: Date()))"
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        dismiss(animated: true) { [weak self] in
            self?.onSelect?(entry)
        }
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let entry = entries[indexPath.row]
        store.remove(entry)
        reload()
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

final class APIKeyEntryViewController: UITableViewController {

    var onDismiss: (() -> Void)?

    private let imgbbField = UITextField()
    private let openWebNinjaField = UITextField()
    private let serpApiField = UITextField()
    private let providerControl = UISegmentedControl(items: ReverseSearchProvider.allCases.map(\.displayName))

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search Settings"
        tableView = UITableView(frame: .zero, style: .insetGrouped)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Save", style: .done, target: self, action: #selector(saveTapped))

        [imgbbField, openWebNinjaField, serpApiField].forEach { field in
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.placeholder = "API Key"
            field.clearButtonMode = .never // the visibility toggle lives in rightView instead

            let toggle = UIButton(type: .system)
            toggle.setImage(UIImage(systemName: "eye"), for: .normal)
            toggle.tintColor = .secondaryLabel
            toggle.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
            toggle.addAction(UIAction { [weak field, weak toggle] _ in
                guard let field, let toggle else { return }
                field.isSecureTextEntry.toggle()
                let symbol = field.isSecureTextEntry ? "eye" : "eye.slash"
                toggle.setImage(UIImage(systemName: symbol), for: .normal)
            }, for: .touchUpInside)
            field.rightView = toggle
            field.rightViewMode = .always
        }
        imgbbField.text = ReverseImageSearchConfig.imgbbAPIKey
        openWebNinjaField.text = ReverseImageSearchConfig.openWebNinjaAPIKey
        serpApiField.text = ReverseImageSearchConfig.serpApiAPIKey

        if let index = ReverseSearchProvider.allCases.firstIndex(of: ReverseImageSearchConfig.provider) {
            providerControl.selectedSegmentIndex = index
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "ImgBB API Key"
        case 1: return "Search Source"
        case 2: return "OpenWeb Ninja API Key"
        case 3: return "SerpApi API Key"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return "Free account at api.imgbb.com → About → API. Stored locally on this device only."
        case 1: return "Choose which service performs the reverse image search. Yandex needs no API key and has no request quota, but relies on Yandex's public web endpoint rather than a documented API, so it can occasionally break without notice."
        case 2: return "Get a free key at openwebninja.com → Reverse Image Search API → Try for Free. Stored locally on this device only."
        case 3: return "Free tier at serpapi.com (100 searches/month). Uses the google_lens engine. Stored locally on this device only."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        let field: UIView
        switch indexPath.section {
        case 0: field = imgbbField
        case 1: field = providerControl
        case 2: field = openWebNinjaField
        default: field = serpApiField
        }

        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8)
        ])
        return cell
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        ReverseImageSearchConfig.imgbbAPIKey = (imgbbField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.openWebNinjaAPIKey = (openWebNinjaField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.serpApiAPIKey = (serpApiField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.provider = ReverseSearchProvider.allCases[providerControl.selectedSegmentIndex]
        dismiss(animated: true) { [weak self] in self?.onDismiss?() }
    }
}

final class FullImageViewController: UIViewController {

    private var image: UIImage
    private let match: ImageMatch?
    private let sourceURL: URL?
    private let onSave: (UIImage) -> Void
    private var didSave = false

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let upgradeSpinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.hidesWhenStopped = true
        s.color = .white
        return s
    }()
    private var imageAspectConstraint: NSLayoutConstraint?

    init(image: UIImage, match: ImageMatch? = nil, sourceURL: URL?, onSave: @escaping (UIImage) -> Void) {
        self.image = image
        self.match = match
        self.sourceURL = sourceURL
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Preview"
        view.backgroundColor = .systemBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Done", style: .plain, target: self, action: #selector(doneTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.down"), style: .plain, target: self, action: #selector(saveTapped))

        if let sourceURL {
            let toolbar = UIToolbar()
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            let openItem = UIBarButtonItem(title: "Open Source", image: UIImage(systemName: "safari"), primaryAction: UIAction { [weak self] _ in self?.openSource() })
            toolbar.items = [.flexibleSpace(), openItem, .flexibleSpace()]
            view.addSubview(toolbar)
            NSLayoutConstraint.activate([
                toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
            self.sourceURLToolbar = toolbar
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        view.addSubview(scrollView)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        let aspectConstraint = imageView.heightAnchor.constraint(equalTo: scrollView.widthAnchor, multiplier: image.size.height / max(image.size.width, 1))
        imageAspectConstraint = aspectConstraint

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: sourceURLToolbar?.topAnchor ?? view.safeAreaLayoutGuide.bottomAnchor),

            imageView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            aspectConstraint
        ])

        upgradeSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(upgradeSpinner)
        NSLayoutConstraint.activate([
            upgradeSpinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            upgradeSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])

        fetchFullResolutionIfNeeded()
    }

    private var sourceURLToolbar: UIToolbar?

    /// The thumbnail shown at first is a provider-hosted proxy image; this quietly swaps in
    /// the real image from the source page once it's downloaded, so what the user ends up
    /// viewing (and saving, if they tap Save after this finishes) is full quality.
    private func fetchFullResolutionIfNeeded() {
        guard let match else { return }
        upgradeSpinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            let best = await FullResolutionImageFetcher.fetch(for: match, fallback: self.image)
            await MainActor.run {
                self.upgradeSpinner.stopAnimating()
                guard best !== self.image else { return }
                self.image = best
                self.imageView.image = best
                self.imageAspectConstraint?.isActive = false
                let newAspect = self.imageView.heightAnchor.constraint(equalTo: self.scrollView.widthAnchor, multiplier: best.size.height / max(best.size.width, 1))
                newAspect.isActive = true
                self.imageAspectConstraint = newAspect
                UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
            }
        }
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        guard !didSave else { return }
        onSave(image)
        didSave = true
        navigationItem.rightBarButtonItem?.image = UIImage(systemName: "checkmark")
    }

    @objc private func openSource() {
        guard let sourceURL else { return }
        UIApplication.shared.open(sourceURL)
    }
}

extension FullImageViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
}

final class TapBannerView: UIView {
    var onTap: (() -> Void)?

    init(icon: String, text: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = .systemOrange
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .systemOrange
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .systemOrange
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [iconView, label, UIView(), chevron])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isUserInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }
}
