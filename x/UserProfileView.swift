//
//  UserProfileView.swift
//  Wz
//
//  Created by rs on 25/08/2026.
//


import UIKit

/// Displays a user's profile (avatar, name, bio, stats) for the "User Info"
/// search mode. Styled to match the app's dark, card-based visual language.
final class UserProfileView: UIView {

    private var avatarTask: URLSessionDataTask?

    private let scrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.showsVerticalScrollIndicator = false
        return sv
    }()

    private let contentStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        return stack
    }()

    private let cardView: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.card
        view.layer.cornerRadius = 20
        return view
    }()

    private let avatarImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 36
        iv.backgroundColor = AppTheme.cardAlt
        iv.image = UIImage(systemName: "person.circle.fill")
        iv.tintColor = AppTheme.secondaryText
        return iv
    }()

    private let nameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 20, weight: .bold)
        l.textColor = AppTheme.primaryText
        l.textAlignment = .center
        return l
    }()

    private let verifiedBadge: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "checkmark.seal.fill"))
        iv.tintColor = AppTheme.accent
        iv.contentMode = .scaleAspectFit
        iv.isHidden = true
        return iv
    }()

    private let nameRow = UIStackView()

    private let usernameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15)
        l.textColor = AppTheme.secondaryText
        l.textAlignment = .center
        return l
    }()

    private let bioLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15)
        l.textColor = AppTheme.primaryText
        l.textAlignment = .center
        l.numberOfLines = 0
        return l
    }()

    private let metaLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13)
        l.textColor = AppTheme.secondaryText
        l.textAlignment = .center
        l.numberOfLines = 0
        return l
    }()

    private let statsStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 8
        return stack
    }()

    private let loadingIndicator: UIActivityIndicatorView = {
        let ai = UIActivityIndicatorView(style: .large)
        ai.color = AppTheme.accent
        ai.hidesWhenStopped = true
        return ai
    }()

    private let placeholderLabel: UILabel = {
        let l = UILabel()
        l.text = "Search a username to view their profile."
        l.font = .systemFont(ofSize: 15)
        l.textColor = AppTheme.secondaryText
        l.textAlignment = .center
        l.numberOfLines = 0
        return l
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        showPlaceholder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundColor = .clear

        addSubview(scrollView)
        addSubview(loadingIndicator)
        addSubview(placeholderLabel)
        scrollView.addSubview(contentStack)

        cardView.addSubview(avatarImageView)
        nameRow.axis = .horizontal
        nameRow.spacing = 4
        nameRow.alignment = .center
        nameRow.addArrangedSubview(nameLabel)
        nameRow.addArrangedSubview(verifiedBadge)
        cardView.addSubview(nameRow)
        cardView.addSubview(usernameLabel)
        cardView.addSubview(bioLabel)
        cardView.addSubview(statsStack)
        cardView.addSubview(metaLabel)

        contentStack.addArrangedSubview(cardView)

        [scrollView, contentStack, cardView, avatarImageView, nameRow,
         usernameLabel, bioLabel, statsStack, metaLabel,
         loadingIndicator, placeholderLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 20),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -20),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            cardView.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: -16),

            avatarImageView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 24),
            avatarImageView.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: 72),
            avatarImageView.heightAnchor.constraint(equalToConstant: 72),

            nameRow.topAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: 12),
            nameRow.leadingAnchor.constraint(greaterThanOrEqualTo: cardView.leadingAnchor, constant: 24),
            nameRow.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -24),
            nameRow.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),

            verifiedBadge.widthAnchor.constraint(equalToConstant: 16),
            verifiedBadge.heightAnchor.constraint(equalToConstant: 16),

            usernameLabel.topAnchor.constraint(equalTo: nameRow.bottomAnchor, constant: 4),
            usernameLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            usernameLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            bioLabel.topAnchor.constraint(equalTo: usernameLabel.bottomAnchor, constant: 14),
            bioLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            bioLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            statsStack.topAnchor.constraint(equalTo: bioLabel.bottomAnchor, constant: 18),
            statsStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            statsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            metaLabel.topAnchor.constraint(equalTo: statsStack.bottomAnchor, constant: 16),
            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            metaLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),
            metaLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -24),

            loadingIndicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),

            placeholderLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40)
        ])
    }

    // MARK: - State

    func showPlaceholder() {
        avatarTask?.cancel()
        scrollView.isHidden = true
        loadingIndicator.stopAnimating()
        placeholderLabel.isHidden = false
    }

    func showLoading() {
        avatarTask?.cancel()
        scrollView.isHidden = true
        placeholderLabel.isHidden = true
        loadingIndicator.startAnimating()
    }

    func showEmpty(message: String) {
        avatarTask?.cancel()
        scrollView.isHidden = true
        loadingIndicator.stopAnimating()
        placeholderLabel.text = message
        placeholderLabel.isHidden = false
    }

    func configure(with profile: UserProfile) {
        loadingIndicator.stopAnimating()
        placeholderLabel.isHidden = true
        scrollView.isHidden = false

        nameLabel.text = profile.name ?? "Unknown"
        verifiedBadge.isHidden = !(profile.isBlueVerified ?? false)
        usernameLabel.text = profile.userName.map { "@\($0)" } ?? ""
        bioLabel.text = profile.description
        bioLabel.isHidden = (profile.description ?? "").isEmpty

        statsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        statsStack.addArrangedSubview(statColumn(value: profile.statusesCount, label: "Posts"))
        statsStack.addArrangedSubview(statColumn(value: profile.following, label: "Following"))
        statsStack.addArrangedSubview(statColumn(value: profile.followers, label: "Followers"))

        var metaParts: [String] = []
        if let location = profile.location, !location.isEmpty {
            metaParts.append("📍 \(location)")
        }
        if let joined = formattedJoinDate(profile.createdAt) {
            metaParts.append("Joined \(joined)")
        }
        metaLabel.text = metaParts.joined(separator: "  ·  ")
        metaLabel.isHidden = metaParts.isEmpty

        avatarTask?.cancel()
        avatarImageView.image = UIImage(systemName: "person.circle.fill")
        guard let avatarUrlString = profile.profilePicture, let url = URL(string: avatarUrlString) else { return }

        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self = self, let data = data, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                self.avatarImageView.image = image
            }
        }
        avatarTask = task
        task.resume()
    }

    private func statColumn(value: Int?, label: String) -> UIView {
        let container = UIStackView()
        container.axis = .vertical
        container.alignment = .center
        container.spacing = 2

        let valueLabel = UILabel()
        valueLabel.font = .systemFont(ofSize: 16, weight: .bold)
        valueLabel.textColor = AppTheme.primaryText
        valueLabel.text = formattedCount(value)

        let captionLabel = UILabel()
        captionLabel.font = .systemFont(ofSize: 12)
        captionLabel.textColor = AppTheme.secondaryText
        captionLabel.text = label

        container.addArrangedSubview(valueLabel)
        container.addArrangedSubview(captionLabel)
        return container
    }

    private func formattedCount(_ value: Int?) -> String {
        guard let value = value else { return "–" }
        switch value {
        case 1_000_000...:
            return String(format: "%.1fM", Double(value) / 1_000_000)
        case 1_000...:
            return String(format: "%.1fK", Double(value) / 1_000)
        default:
            return "\(value)"
        }
    }

    /// TwitterAPI.io returns createdAt as e.g. "Thu Dec 13 08:41:26 +0000 2007".
    private func formattedJoinDate(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let inputFormatter = DateFormatter()
        inputFormatter.locale = Locale(identifier: "en_US_POSIX")
        inputFormatter.dateFormat = "EEE MMM d HH:mm:ss Z yyyy"

        guard let date = inputFormatter.date(from: raw) else { return nil }
        let outputFormatter = DateFormatter()
        outputFormatter.dateFormat = "MMMM yyyy"
        return outputFormatter.string(from: date)
    }
}