//
//  RSCodPressControl.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  RSCodHeaderCard.swift
//  Grim
//
//  Building blocks for the RS COD header card:
//  - CODList progress maths (checked items / total items)
//  - RSCodProgressRing  : animated ring (big one with % / checkmark, tiny one for chips)
//  - RSCodListChip      : one tappable chip per list with its own tiny ring
//  - RSCodPressControl  : UIControl that springs when pressed (used for the active-list panel)
//  - RSCodPressButton   : UIButton that springs when pressed
//

import UIKit

// MARK: - Progress maths

extension CODList {
    /// Checked items vs. all items, across every category of the list.
    var progressCounts: (done: Int, total: Int) {
        var done = 0
        var total = 0
        for cat in categories {
            total += cat.items.count
            for item in cat.items where item.isChecked { done += 1 }
        }
        return (done: done, total: total)
    }
}

// MARK: - Press animation

extension UIView {
    /// Small spring "squish" used by every tappable thing in the card.
    func rsPressAnimate(_ down: Bool, scale: CGFloat = 0.95) {
        UIView.animate(withDuration: down ? 0.12 : 0.4,
                       delay: 0,
                       usingSpringWithDamping: down ? 1.0 : 0.55,
                       initialSpringVelocity: 0.6,
                       options: [.allowUserInteraction, .beginFromCurrentState],
                       animations: {
            self.transform = down ? CGAffineTransform(scaleX: scale, y: scale) : .identity
        })
    }

    /// Horizontal shake (used when an upload fails).
    func rsShake() {
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values   = [0, -6, 6, -4, 4, -2, 0]
        a.duration = 0.4
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "rs.shake")
    }
}

final class RSCodPressControl: UIControl {
    override var isHighlighted: Bool {
        didSet { if oldValue != isHighlighted { rsPressAnimate(isHighlighted, scale: 0.97) } }
    }
}

final class RSCodPressButton: UIButton {
    override var isHighlighted: Bool {
        didSet { if oldValue != isHighlighted { rsPressAnimate(isHighlighted, scale: 0.9) } }
    }
}

// MARK: - Progress ring

final class RSCodProgressRing: UIView {

    private let trackLayer    = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let lineWidth: CGFloat
    private let showsCenter: Bool

    private let centerLabel = UILabel()
    private let checkView   = UIImageView()

    private(set) var progress: CGFloat = 0

    var ringColor: UIColor = CODDS.accent {
        didSet { applyColors() }
    }

    /// - Parameters:
    ///   - lineWidth: stroke width of the ring.
    ///   - showsCenter: true = shows a % label (or a checkmark when complete) in the middle.
    init(lineWidth: CGFloat, showsCenter: Bool, centerFontSize: CGFloat = 12) {
        self.lineWidth   = lineWidth
        self.showsCenter = showsCenter
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        backgroundColor = .clear

        trackLayer.fillColor   = UIColor.clear.cgColor
        trackLayer.strokeColor = UIColor(white: 1, alpha: 0.09).cgColor
        trackLayer.lineWidth   = lineWidth

        progressLayer.fillColor = UIColor.clear.cgColor
        progressLayer.lineWidth = lineWidth
        progressLayer.lineCap   = .round
        progressLayer.strokeEnd = 0

        layer.addSublayer(trackLayer)
        layer.addSublayer(progressLayer)

        // Soft glow, only shown during the "complete" pulse.
        layer.shadowOffset  = .zero
        layer.shadowRadius  = 8
        layer.shadowOpacity = 0

        if showsCenter {
            centerLabel.translatesAutoresizingMaskIntoConstraints = false
            centerLabel.font = CODDS.rounded(centerFontSize, .heavy)
            centerLabel.textColor = CODDS.textPrimary
            centerLabel.textAlignment = .center
            centerLabel.adjustsFontSizeToFitWidth = true
            centerLabel.minimumScaleFactor = 0.6
            addSubview(centerLabel)

            checkView.translatesAutoresizingMaskIntoConstraints = false
            checkView.contentMode = .scaleAspectFit
            checkView.image = UIImage(systemName: "checkmark",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: centerFontSize + 4,
                                                                                     weight: .heavy))
            checkView.alpha = 0
            checkView.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
            addSubview(checkView)

            NSLayoutConstraint.activate([
                centerLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
                centerLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                centerLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -(lineWidth * 2 + 4)),
                checkView.centerXAnchor.constraint(equalTo: centerXAnchor),
                checkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = max(0, (min(bounds.width, bounds.height) - lineWidth) / 2)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = UIBezierPath(arcCenter: center,
                                radius: radius,
                                startAngle: -CGFloat.pi / 2,
                                endAngle: CGFloat.pi * 1.5,
                                clockwise: true).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame    = bounds
        progressLayer.frame = bounds
        trackLayer.path     = path
        progressLayer.path  = path
        CATransaction.commit()
    }

    private func applyColors() {
        // Standalone CAShapeLayer → colour change fades implicitly.
        progressLayer.strokeColor = ringColor.cgColor
        layer.shadowColor         = ringColor.cgColor
        checkView.tintColor       = ringColor
    }

    /// Sets the ring fill (0…1). Animated = spring sweep from the current on-screen value.
    func setProgress(_ value: CGFloat, animated: Bool) {
        let target  = max(0, min(1, value))
        let current = progressLayer.presentation()?.strokeEnd ?? progressLayer.strokeEnd
        progress = target

        progressLayer.removeAnimation(forKey: "rs.progress")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayer.strokeEnd = target
        CATransaction.commit()

        guard animated, abs(current - target) > 0.0005 else { return }
        let anim = CASpringAnimation(keyPath: "strokeEnd")
        anim.fromValue = current
        anim.toValue   = target
        anim.mass      = 1
        anim.stiffness = 140
        anim.damping   = 17
        anim.initialVelocity = 0
        anim.duration  = anim.settlingDuration
        progressLayer.add(anim, forKey: "rs.progress")
    }

    /// Middle content: % text, or a checkmark that pops in when the list is complete.
    func setCenter(text: String, complete: Bool, animated: Bool) {
        guard showsCenter else { return }
        if animated && centerLabel.text != text {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            centerLabel.layer.add(fade, forKey: "rs.fade")
        }
        centerLabel.text = text

        let changes = {
            self.centerLabel.alpha   = complete ? 0 : 1
            self.centerLabel.transform = complete ? CGAffineTransform(scaleX: 0.6, y: 0.6) : .identity
            self.checkView.alpha     = complete ? 1 : 0
            self.checkView.transform = complete ? .identity : CGAffineTransform(scaleX: 0.3, y: 0.3)
        }
        if animated {
            UIView.animate(withDuration: 0.5, delay: 0,
                           usingSpringWithDamping: 0.55, initialSpringVelocity: 0.5,
                           options: [.allowUserInteraction, .beginFromCurrentState],
                           animations: changes)
        } else {
            changes()
        }
    }

    /// Bounce + glow, played when a list reaches 100 %.
    func pulse() {
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values   = [1.0, 1.18, 0.95, 1.0]
        scale.keyTimes = [0, 0.35, 0.7, 1]
        scale.duration = 0.55
        layer.add(scale, forKey: "rs.pulse")

        let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        glow.values   = [0, 0.9, 0]
        glow.keyTimes = [0, 0.3, 1]
        glow.duration = 1.0
        layer.add(glow, forKey: "rs.glow")
    }
}

// MARK: - List chip (one per list, tiny ring inside)

final class RSCodListChip: UIControl {

    let ring = RSCodProgressRing(lineWidth: 2.5, showsCenter: false)
    private let nameLabel  = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 15
        layer.cornerCurve  = .continuous
        layer.borderWidth  = 1
        isAccessibilityElement = true
        accessibilityTraits = .button

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingTail

        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        [ring, nameLabel, countLabel].forEach {
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            ring.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 16),
            ring.heightAnchor.constraint(equalToConstant: 16),

            nameLabel.leadingAnchor.constraint(equalTo: ring.trailingAnchor, constant: 6),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120),

            countLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { if oldValue != isHighlighted { rsPressAnimate(isHighlighted, scale: 0.92) } }
    }

    func configure(name: String, done: Int, total: Int, active: Bool, animated: Bool) {
        let complete = total > 0 && done == total
        nameLabel.text  = name
        countLabel.text = total == 0 ? "–" : "\(done)/\(total)"
        accessibilityLabel = "\(name), \(done) of \(total) checked"
        accessibilityTraits = active ? [.button, .selected] : .button

        ring.ringColor = complete ? CODDS.success : CODDS.accent
        ring.setProgress(total == 0 ? 0 : CGFloat(done) / CGFloat(total), animated: animated)

        let bg: UIColor     = active ? CODDS.accent.withAlphaComponent(0.16) : UIColor(white: 1, alpha: 0.04)
        let border: UIColor = active ? CODDS.accent.withAlphaComponent(0.45) : CODDS.border
        let nameColor: UIColor  = active ? CODDS.textPrimary : CODDS.textSecond
        let countColor: UIColor = complete ? CODDS.success : (active ? CODDS.accent : CODDS.textMuted)

        layer.borderColor = border.cgColor
        let apply = {
            self.backgroundColor      = bg
            self.nameLabel.textColor  = nameColor
            self.countLabel.textColor = countColor
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState],
                           animations: apply)
        } else {
            apply()
        }
    }
}
