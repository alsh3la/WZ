import UIKit

// MARK: - App Theme

/// Shared colors matching the app's dark, card-based visual language
/// (see MenuView's MenuRow: near-black background, dark rounded cards,
/// blue accent, white/gray text).
enum AppTheme {
    static let background = UIColor.black
    static let card = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    static let cardAlt = UIColor(red: 0.15, green: 0.15, blue: 0.17, alpha: 1)
    static let accent = UIColor.systemBlue
    static let primaryText = UIColor.white
    static let secondaryText = UIColor(white: 0.7, alpha: 1)
}

// MARK: - Keychain Manager

public struct KeychainManager {
    private static let service = "com.twitterapi.io.client"
    private static let account = "apiKey"

    public static func saveApiKey(_ key: String) {
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        SecItemDelete(query as CFDictionary) // Delete if exists

        // NOTE: the value itself must be attached via kSecValueData, or the
        // item is added with no payload and loadApiKey() will never find it.
        var attributes = query
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    public static func loadApiKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let key = String(data: data, encoding: .utf8) {
            return key
        }
        return nil
    }

    public static func deleteApiKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - API Key Setup View

protocol ApiViewDelegate: AnyObject {
    func didSaveApiKey(_ key: String)
}

class ApiView: UIView {

    weak var delegate: ApiViewDelegate?

    private var cardCenterYConstraint: NSLayoutConstraint?

    private let scrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.keyboardDismissMode = .interactive
        sv.showsVerticalScrollIndicator = false
        return sv
    }()

    private let contentView = UIView()

    private let iconBadge: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.accent.withAlphaComponent(0.15)
        view.layer.cornerRadius = 16
        return view
    }()

    private let iconImageView: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "key.fill"))
        iv.tintColor = AppTheme.accent
        iv.contentMode = .scaleAspectFit
        return iv
    }()

    private let cardView: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.card
        view.layer.cornerRadius = 20
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.3
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.layer.shadowRadius = 16
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.text = "TwitterAPI.io Key"
        label.font = .systemFont(ofSize: 22, weight: .bold)
        label.textColor = AppTheme.primaryText
        label.textAlignment = .center
        return label
    }()

    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.text = "Enter your API key to start searching tweets. It's stored securely in your device's Keychain."
        label.font = .systemFont(ofSize: 14)
        label.textColor = AppTheme.secondaryText
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private let apiKeyTextField: UITextField = {
        let tf = UITextField()
        tf.borderStyle = .none
        tf.backgroundColor = AppTheme.cardAlt
        tf.textColor = AppTheme.primaryText
        tf.attributedPlaceholder = NSAttributedString(
            string: "Paste your API key here...",
            attributes: [.foregroundColor: AppTheme.secondaryText]
        )
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.isSecureTextEntry = true
        tf.keyboardAppearance = .dark
        tf.font = .systemFont(ofSize: 16)
        tf.layer.cornerRadius = 12
        tf.clearButtonMode = .whileEditing

        // Inset the text so it doesn't butt up against the rounded edge.
        tf.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        tf.leftViewMode = .always
        tf.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        tf.rightViewMode = .always
        return tf
    }()

    private let saveButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.setTitle("Save & Continue", for: .normal)
        btn.backgroundColor = AppTheme.accent
        btn.setTitleColor(.white, for: .normal)
        btn.layer.cornerRadius = 14
        btn.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        btn.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        return btn
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        registerForKeyboardNotifications()

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        backgroundColor = AppTheme.background
        apiKeyTextField.delegate = self

        addSubview(scrollView)
        scrollView.addSubview(contentView)
        contentView.addSubview(cardView)

        iconBadge.addSubview(iconImageView)
        cardView.addSubview(iconBadge)
        cardView.addSubview(titleLabel)
        cardView.addSubview(subtitleLabel)
        cardView.addSubview(apiKeyTextField)
        cardView.addSubview(saveButton)

        [scrollView, contentView, cardView, iconBadge, iconImageView,
         titleLabel, subtitleLabel, apiKeyTextField, saveButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        // scrollView fills self edge-to-edge; contentView pins to scrollView's
        // content area with a width equal to the frame, so the card can
        // center vertically when there's room and scroll when the keyboard
        // shrinks the visible area.
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            contentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.heightAnchor),

            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),

            iconBadge.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 24),
            iconBadge.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 56),
            iconBadge.heightAnchor.constraint(equalToConstant: 56),

            iconImageView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 26),
            iconImageView.heightAnchor.constraint(equalToConstant: 26),

            titleLabel.topAnchor.constraint(equalTo: iconBadge.bottomAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            subtitleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            apiKeyTextField.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 22),
            apiKeyTextField.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            apiKeyTextField.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),
            apiKeyTextField.heightAnchor.constraint(equalToConstant: 50),

            saveButton.topAnchor.constraint(equalTo: apiKeyTextField.bottomAnchor, constant: 16),
            saveButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            saveButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),
            saveButton.heightAnchor.constraint(equalToConstant: 52),
            saveButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -24)
        ])

        // Card centers vertically by default; the min/max constraints keep
        // it fully on screen (and scrollable) once the keyboard shrinks
        // the visible area, instead of letting it clip off-screen.
        let centerY = cardView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        centerY.priority = .defaultHigh
        cardCenterYConstraint = centerY

        let minTop = cardView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 24)
        let maxBottom = cardView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -24)

        NSLayoutConstraint.activate([centerY, minTop, maxBottom])
    }

    // MARK: - Keyboard handling

    private func registerForKeyboardNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil
        )
    }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let duration = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }

        // Convert the keyboard's end frame into this view's coordinate space
        // so the height is correct even if the keyboard is undocked/floating.
        let keyboardFrameInView = convert(endFrame, from: window)
        let overlap = max(0, bounds.maxY - keyboardFrameInView.minY)

        scrollView.contentInset.bottom = overlap
        scrollView.verticalScrollIndicatorInsets.bottom = overlap

        UIView.animate(withDuration: duration, animations: {
            self.layoutIfNeeded()
        }, completion: { _ in
            // Now that the scroll view has the correct inset, actually
            // scroll the active field above the keyboard instead of
            // leaving it hidden until the user scrolls manually.
            self.scrollActiveFieldIntoView()
        })
    }

    private func scrollActiveFieldIntoView() {
        guard apiKeyTextField.isFirstResponder else { return }
        let fieldFrame = apiKeyTextField.convert(apiKeyTextField.bounds, to: scrollView)
        // Add a little breathing room below the field (e.g. the button).
        let targetRect = fieldFrame.insetBy(dx: 0, dy: -saveButton.frame.height - 24)
        scrollView.scrollRectToVisible(targetRect, animated: true)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let duration = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }

        scrollView.contentInset.bottom = 0
        scrollView.verticalScrollIndicatorInsets.bottom = 0

        UIView.animate(withDuration: duration) {
            self.layoutIfNeeded()
        }
    }

    @objc private func dismissKeyboard() {
        apiKeyTextField.resignFirstResponder()
    }

    @objc private func saveTapped() {
        guard let key = apiKeyTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            shake(apiKeyTextField)
            return
        }
        KeychainManager.saveApiKey(key)
        delegate?.didSaveApiKey(key)
    }

    private func shake(_ view: UIView) {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [-8, 8, -6, 6, -3, 3, 0]
        animation.duration = 0.4
        view.layer.add(animation, forKey: "shake")
    }
}

// MARK: - UITextFieldDelegate

extension ApiView: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        saveTapped()
        return true
    }
}
