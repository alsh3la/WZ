import UIKit

class TweetCell: UITableViewCell {

    static let identifier = "TweetCell"

    /// Tracks the in-flight avatar request so a slow response can't land on
    /// a cell that's since been reused for a different tweet.
    private var avatarTask: URLSessionDataTask?

    private let cardView: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.card
        view.layer.cornerRadius = 16
        return view
    }()

    private let avatarImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 22
        iv.backgroundColor = AppTheme.cardAlt
        iv.image = UIImage(systemName: "person.circle.fill")
        iv.tintColor = AppTheme.secondaryText
        return iv
    }()

    private let nameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15, weight: .bold)
        l.textColor = AppTheme.primaryText
        return l
    }()

    private let verifiedBadge: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "checkmark.seal.fill"))
        iv.tintColor = AppTheme.accent
        iv.contentMode = .scaleAspectFit
        iv.isHidden = true
        return iv
    }()

    private let usernameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13, weight: .regular)
        l.textColor = AppTheme.secondaryText
        return l
    }()

    private let tweetTextLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15)
        l.textColor = AppTheme.primaryText
        l.numberOfLines = 0
        return l
    }()

    private let statsLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 12, weight: .medium)
        l.textColor = AppTheme.secondaryText
        return l
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundColor = .clear
        selectionStyle = .none
        contentView.backgroundColor = .clear

        contentView.addSubview(cardView)
        cardView.addSubview(avatarImageView)
        cardView.addSubview(nameLabel)
        cardView.addSubview(verifiedBadge)
        cardView.addSubview(usernameLabel)
        cardView.addSubview(tweetTextLabel)
        cardView.addSubview(statsLabel)

        [cardView, avatarImageView, nameLabel, verifiedBadge,
         usernameLabel, tweetTextLabel, statsLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            avatarImageView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 14),
            avatarImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            avatarImageView.widthAnchor.constraint(equalToConstant: 44),
            avatarImageView.heightAnchor.constraint(equalToConstant: 44),

            nameLabel.topAnchor.constraint(equalTo: avatarImageView.topAnchor, constant: -1),
            nameLabel.leadingAnchor.constraint(equalTo: avatarImageView.trailingAnchor, constant: 12),

            verifiedBadge.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            verifiedBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 4),
            verifiedBadge.widthAnchor.constraint(equalToConstant: 14),
            verifiedBadge.heightAnchor.constraint(equalToConstant: 14),
            verifiedBadge.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -14),

            usernameLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            usernameLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            usernameLabel.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -14),

            tweetTextLabel.topAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: 12),
            tweetTextLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            tweetTextLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),

            statsLabel.topAnchor.constraint(equalTo: tweetTextLabel.bottomAnchor, constant: 10),
            statsLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -14),
            statsLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -14)
        ])
    }

    func configure(with tweet: Tweet) {
        nameLabel.text = tweet.author?.fullName ?? "Unknown"
        usernameLabel.text = "@\(tweet.author?.userName ?? "unknown")"
        tweetTextLabel.text = tweet.text
        verifiedBadge.isHidden = !(tweet.author?.isBlueVerified ?? false)

        let likes = tweet.favorites ?? 0
        let retweets = tweet.retweets ?? 0
        let replies = tweet.replies ?? 0
        statsLabel.text = "♥ \(likes)   ↻ \(retweets)   ↩ \(replies)"

        avatarTask?.cancel()
        avatarImageView.image = UIImage(systemName: "person.circle.fill")

        guard let avatarUrlString = tweet.author?.avatar, let url = URL(string: avatarUrlString) else { return }

        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self = self, let data = data, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                // Only apply the image if this cell hasn't been reused for
                // a different tweet in the meantime.
                guard self.usernameLabel.text == "@\(tweet.author?.userName ?? "unknown")" else { return }
                self.avatarImageView.image = image
            }
        }
        avatarTask = task
        task.resume()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarTask?.cancel()
        avatarTask = nil
        avatarImageView.image = UIImage(systemName: "person.circle.fill")
        nameLabel.text = nil
        usernameLabel.text = nil
        tweetTextLabel.text = nil
        statsLabel.text = nil
        verifiedBadge.isHidden = true
    }
}
