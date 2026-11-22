//
//  SearchSettingsViewController.swift
//  Grim · API Keys rollout (Reverse Image Search)
//
//  Replaces APIKeyEntryViewController (ReverseImageSearchScreens.swift). Same sheet, but the
//  three key text fields are gone: each provider is a status row that opens API Manager.
//  Save writes only the search source, so it can never overwrite a synced key with "".
//

import UIKit

final class SearchSettingsViewController: UITableViewController, APIKeyBindable {

    var onDismiss: (() -> Void)?

    private let providerControl = UISegmentedControl(items: ReverseSearchProvider.allCases.map(\.displayName))
    private let keyRows: [APIProviderID] = [.imgbb, .openWebNinja, .serpApi]
    private var apiKeyTask: Task<Void, Never>?

    var requiredProviders: [APIProviderID] { keyRows }
    func apiKeysDidChange() { tableView.reloadSections(IndexSet(integer: 1), with: .none) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search Settings"
        tableView = UITableView(frame: .zero, style: .insetGrouped)
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Save", style: .done, target: self, action: #selector(saveTapped))
        if let index = ReverseSearchProvider.allCases.firstIndex(of: ReverseImageSearchConfig.provider) {
            providerControl.selectedSegmentIndex = index
        }
        apiKeyTask = observeAPIKeys()
    }

    deinit { apiKeyTask?.cancel() }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : keyRows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Search Source" : "API Keys"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0:
            return "Choose which service performs the reverse image search. Yandex needs no API key and has no request quota, but relies on Yandex's public web endpoint rather than a documented API, so it can occasionally break without notice."
        default:
            return "Keys are managed in Settings › API Manager and sync from R2. ImgBB hosts the image for OpenWeb Ninja and SerpApi."
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            cell.selectionStyle = .none
            providerControl.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(providerControl)
            NSLayoutConstraint.activate([
                providerControl.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                providerControl.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                providerControl.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                providerControl.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8)
            ])
            return cell
        }
        let id = keyRows[indexPath.row]
        let (status, color) = APIKeyUIKitBinder.statusText(id)
        var config = UIListContentConfiguration.valueCell()
        config.text = APIProviderRegistry.name(id)
        config.secondaryText = status                       // status only, never the value
        config.secondaryTextProperties.color = color
        config.image = UIImage(systemName: APIProviderRegistry.provider(id)?.symbol ?? "key")
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityLabel = "\(APIProviderRegistry.name(id)) key, \(status)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        APIKeyUIKitBinder.presentManager(for: keyRows[indexPath.row], from: self)
    }

    @objc private func cancelTapped() {
        dismiss(animated: true) { [weak self] in self?.onDismiss?() }
    }

    @objc private func saveTapped() {
        ReverseImageSearchConfig.provider = ReverseSearchProvider.allCases[providerControl.selectedSegmentIndex]
        dismiss(animated: true) { [weak self] in self?.onDismiss?() }
    }
}

extension TapBannerView {
    /// TapBannerView keeps its label private; it is the only UILabel in its stack.
    func setText(_ text: String) {
        let stack = subviews.compactMap { $0 as? UIStackView }.first
        stack?.arrangedSubviews.compactMap { $0 as? UILabel }.first?.text = text
        accessibilityLabel = text
    }
}
