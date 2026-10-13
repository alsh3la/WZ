//
//  SubtitleOverlayView.swift
//  RS Infinity
//
//  ┌──────────────────────────────────────────────────────────┐
//  │  Properties you can set at any time (live, no rebuild):   │
//  │    fontSize      – CGFloat pt size (default 20)           │
//  │    fontColorHex  – 0xRRGGBB integer (default 0xFFFFFF)    │
//  │    bgOpacity     – 0…255 (0 = none, 128 = semi, 230=black)│
//  │    shadow        – Bool, drop shadow under text           │
//  ├──────────────────────────────────────────────────────────┤
//  │  Call setText(_:) every display-link tick with the result │
//  │  of SubtitleEngine.subtitle(at:). Pass nil to hide.       │
//  └──────────────────────────────────────────────────────────┘
//
//  Layout:
//    SubtitleOverlayView  (clear, no interaction)
//      └─ bgBox  (UIView — carries the black background + corner radius)
//           └─ label  (UILabel — plain text only, never attributedText)
//
//  Using a separate bgBox means backgroundColor, cornerRadius, and padding
//  are all independent of whatever text the label holds.  setText() can call
//  label.text = … as many times per second as it likes without losing styling.

import UIKit

final class SubtitleOverlayView: UIView {

    // MARK: - Configurable

    /// Point size of the subtitle font.
    var fontSize: CGFloat = 20 {
        didSet { guard fontSize != oldValue else { return }; applyStyle() }
    }

    /// Text colour as 0xRRGGBB integer (alpha always 1).
    var fontColorHex: Int = 0xFFFFFF {
        didSet { guard fontColorHex != oldValue else { return }; applyStyle() }
    }

    /// Black-background opacity 0…255.
    ///  0   → no background
    ///  128 → semi-transparent black
    ///  230 → near-solid black  ("Black" option in settings)
    var bgOpacity: Int = 0 {
        didSet { guard bgOpacity != oldValue else { return }; applyStyle() }
    }

    /// Whether to add a drop shadow (improves legibility on bright frames).
    var shadow: Bool = true {
        didSet { guard shadow != oldValue else { return }; applyStyle() }
    }

    // MARK: - Private views

    /// Carries the black background fill, corner radius, and padding insets.
    private let bgBox = UIView()

    /// Plain text label — only `.text` is ever written, never `.attributedText`.
    private let label = UILabel()

    // Padding around label inside bgBox — visible only when bgOpacity > 0.
    private let hPad: CGFloat = 10
    private let vPad: CGFloat =  4

    // Padding constraints for bgBox→label (need refs to activate/deactivate)
    private var paddingConstraints: [NSLayoutConstraint] = []

    /// Tracks last text to skip redundant fade cycles.
    private var lastText: String? = nil

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor          = .clear
        isUserInteractionEnabled = false

        // ── bgBox ─────────────────────────────────────────────────────────────
        bgBox.backgroundColor        = .clear
        bgBox.layer.cornerRadius     = 6
        bgBox.clipsToBounds          = true
        bgBox.alpha                  = 0   // hidden until first subtitle arrives
        bgBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bgBox)

        // bgBox: horizontally centred, hugs label + padding, sits at the bottom
        NSLayoutConstraint.activate([
            bgBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            bgBox.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            bgBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            bgBox.bottomAnchor.constraint(equalTo: bottomAnchor),
            bgBox.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
        ])

        // ── label ─────────────────────────────────────────────────────────────
        label.numberOfLines         = 0
        label.textAlignment         = .center
        label.lineBreakMode         = .byWordWrapping
        label.backgroundColor       = .clear   // background lives on bgBox, not label
        label.alpha                 = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        bgBox.addSubview(label)

        // Padding constraints (stored so we can swap values without deactivating)
        let top    = label.topAnchor.constraint(equalTo: bgBox.topAnchor, constant: vPad)
        let bottom = label.bottomAnchor.constraint(equalTo: bgBox.bottomAnchor, constant: -vPad)
        let lead   = label.leadingAnchor.constraint(equalTo: bgBox.leadingAnchor, constant: hPad)
        let trail  = label.trailingAnchor.constraint(equalTo: bgBox.trailingAnchor, constant: -hPad)
        paddingConstraints = [top, bottom, lead, trail]
        NSLayoutConstraint.activate(paddingConstraints)

        applyStyle()
    }

    // MARK: - Public API

    /// Updates the displayed subtitle text.
    /// Call every CADisplayLink tick — cheap, exits immediately when text hasn't changed.
    func setText(_ text: String?) {
        let cleaned = text.flatMap { $0.isEmpty ? nil : $0 }
        guard cleaned != lastText else { return }
        lastText = cleaned

        if let str = cleaned {
            label.text = str
            if label.alpha < 0.95 {
                label.layer.removeAllAnimations()
                bgBox.layer.removeAllAnimations()
                UIView.animate(withDuration: 0.12,
                               delay: 0,
                               options: [.beginFromCurrentState, .curveEaseOut]) {
                    self.label.alpha = 1
                    self.bgBox.alpha = 1
                }
            }
        } else {
            label.layer.removeAllAnimations()
            bgBox.layer.removeAllAnimations()
            UIView.animate(withDuration: 0.18,
                           delay: 0,
                           options: [.beginFromCurrentState, .curveEaseIn]) {
                self.label.alpha = 0
                self.bgBox.alpha = 0
            } completion: { finished in
                if finished { self.label.text = nil }
            }
        }
    }

    // MARK: - Styling

    private func applyStyle() {
        // Font
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)

        // Text colour  (0xRRGGBB → UIColor)
        let r = CGFloat((fontColorHex >> 16) & 0xFF) / 255.0
        let g = CGFloat((fontColorHex >>  8) & 0xFF) / 255.0
        let b = CGFloat( fontColorHex        & 0xFF) / 255.0
        label.textColor = UIColor(red: r, green: g, blue: b, alpha: 1)

        // Black background on bgBox — label stays clear so colour/shadow are clean
        if bgOpacity > 0 {
            let alpha = CGFloat(min(bgOpacity, 255)) / 255.0
            bgBox.backgroundColor    = UIColor.black.withAlphaComponent(alpha)
            bgBox.layer.cornerRadius = 6
        } else {
            bgBox.backgroundColor    = .clear
            bgBox.layer.cornerRadius = 0
        }

        // Padding: non-zero only when the box is visible
        let pad: CGFloat = bgOpacity > 0 ? vPad : 0
        let hP:  CGFloat = bgOpacity > 0 ? hPad : 0
        // top, bottom, leading, trailing (order matches paddingConstraints array)
        let values: [CGFloat] = [pad, -pad, hP, -hP]
        zip(paddingConstraints, values).forEach { $0.constant = $1 }

        // Drop shadow on the label text (always black outline, great contrast)
        if shadow {
            label.layer.shadowColor   = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.9
            label.layer.shadowRadius  = 2.5
            label.layer.shadowOffset  = CGSize(width: 0, height: 1)
            label.layer.masksToBounds = false
        } else {
            label.layer.shadowOpacity = 0
        }
    }
}
