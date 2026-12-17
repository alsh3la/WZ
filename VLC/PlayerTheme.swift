//
//  VLCPlayerStreamStyle.swift
//  RS Infinity
//
//  UIKit port of the stream player's look (PlayerControlsBar + PlayerOptionsPanel)
//  for the local-media VLCPlayerViewController:
//    • PlayerTheme            – accent gradient, themed scrubber images, glass helpers
//    • PlayerNextCapsule      – "Next · <title> ⏭" capsule (black surface)
//    • PlayerOptionsCardView  – bottom card with chip tabs (Subtitles / Audio / Display)
//

import UIKit

// MARK: - Theme

enum PlayerTheme {
    // Black UI: `surface` fills buttons and capsules; `accent` (white) marks progress,
    // selection and icons so they stay visible on dark video.
    static let surface  = UIColor(red: 0x0A/255, green: 0x0A/255, blue: 0x0A/255, alpha: 1)
    static let edge     = UIColor.white.withAlphaComponent(0.22)
    static let accent   = UIColor.white
    static let accentB  = UIColor.white.withAlphaComponent(0.85)
    static let trackOff = UIColor.white.withAlphaComponent(0.22)
    static let glassTint = UIColor.black.withAlphaComponent(0.55)
    static let glassEdge = UIColor.white.withAlphaComponent(0.10)

    /// Rounded gradient bar used as the slider's played-track image (5 pt tall).
    static func trackImage(height: CGFloat = 5) -> UIImage {
        let size = CGSize(width: 64, height: height)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: rect, cornerRadius: height / 2).addClip()
            let space = CGColorSpaceCreateDeviceRGB()
            let g = CGGradient(colorsSpace: space,
                               colors: [accent.cgColor, accentB.cgColor] as CFArray,
                               locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero,
                                             end: CGPoint(x: size.width, y: 0), options: [])
        }
        return img.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: height / 2,
                                                              bottom: 0, right: height / 2), resizingMode: .stretch)
    }

    static func offTrackImage(height: CGFloat = 5) -> UIImage {
        let size = CGSize(width: 64, height: height)
        let img = UIGraphicsImageRenderer(size: size).image { _ in
            trackOff.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                         cornerRadius: height / 2).fill()
        }
        return img.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: height / 2,
                                                              bottom: 0, right: height / 2), resizingMode: .stretch)
    }

    /// White thumb, accent ring, accent glow (like the SwiftUI scrubber).
    static func thumbImage(diameter: CGFloat) -> UIImage {
        let pad: CGFloat = 8                       // room for the glow
        let size = CGSize(width: diameter + pad * 2, height: diameter + pad * 2)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let circle = CGRect(x: pad, y: pad, width: diameter, height: diameter)
            c.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            UIColor.white.setFill()
            c.fillEllipse(in: circle)
            c.setShadow(offset: .zero, blur: 0, color: nil)
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Applies the themed look to a slider. `scrubbing` grows the thumb (16 → 22).
    static func style(_ slider: UISlider, scrubbing: Bool) {
        slider.setMinimumTrackImage(trackImage(height: scrubbing ? 8 : 5), for: .normal)
        slider.setMaximumTrackImage(offTrackImage(height: scrubbing ? 8 : 5), for: .normal)
        slider.setThumbImage(thumbImage(diameter: scrubbing ? 22 : 16), for: .normal)
        slider.setThumbImage(thumbImage(diameter: 22), for: .highlighted)
    }

    static func glass(_ style: UIBlurEffect.Style = .systemUltraThinMaterialDark) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: style))
    }

    /// Black frosted glass: blur + black tint + hairline edge. Not interactive.
    static func blackGlass(cornerRadius: CGFloat) -> UIVisualEffectView {
        let v = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        v.contentView.backgroundColor = glassTint
        v.layer.cornerRadius = cornerRadius
        v.layer.cornerCurve  = .continuous
        v.layer.borderWidth  = 1
        v.layer.borderColor  = glassEdge.cgColor
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        return v
    }

    /// Pins black glass behind `view`'s content, edge to edge.
    static func backWithGlass(_ view: UIView, cornerRadius: CGFloat) {
        let g = blackGlass(cornerRadius: cornerRadius)
        g.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(g, at: 0)
        NSLayoutConstraint.activate([
            g.topAnchor.constraint(equalTo: view.topAnchor),
            g.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            g.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            g.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // Keep a button's icon above the glass.
        if let iv = (view as? UIButton)?.imageView { view.bringSubviewToFront(iv) }
    }

    /// Bottom-row chip: black glass capsule, white icon + optional label, 36 pt tall.
    static func styleChip(_ btn: UIButton, symbol: String?, title: String?) {
        var cfg = UIButton.Configuration.plain()
        if let symbol {
            cfg.image = UIImage(systemName: symbol,
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        }
        cfg.imagePadding = 6
        cfg.title = title
        cfg.baseForegroundColor = .white
        let side: CGFloat = title == nil ? 0 : 14
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side)
        cfg.background.backgroundColor = glassTint
        cfg.background.strokeColor = glassEdge
        cfg.background.strokeWidth = 1
        cfg.cornerStyle = .capsule
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var a = $0; a.font = .systemFont(ofSize: 13, weight: .semibold); return a
        }
        btn.configuration = cfg
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        if title == nil { btn.widthAnchor.constraint(equalToConstant: 36).isActive = true }
    }

    /// Highlights a chip (e.g. sleep timer running): white fill, black content.
    static func setChipActive(_ btn: UIButton, _ on: Bool) {
        btn.configuration?.background.backgroundColor = on ? .white : glassTint
        btn.configuration?.baseForegroundColor = on ? .black : .white
    }
}

// MARK: - Next capsule

/// "Next: <title> ⏭" capsule shown in the time row when a next episode is queued.
final class PlayerNextCapsule: UIControl {
    private let blur  = UIView()
    private let label = UILabel()
    private let icon  = UIImageView(image: UIImage(
        systemName: "forward.end.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        blur.isUserInteractionEnabled = false
        blur.backgroundColor = PlayerTheme.surface
        blur.layer.borderWidth = 1
        blur.layer.borderColor = PlayerTheme.edge.cgColor
        blur.clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        icon.tintColor = .white
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [label, icon])
        row.spacing = 6; row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.layer.cornerRadius = bounds.height / 2
    }

    func configure(title: String?) {
        isHidden = (title == nil)
        label.text = title.map { "Next · \($0)" }
    }

    override var isHighlighted: Bool {
        didSet { UIView.animate(withDuration: 0.12) { self.alpha = self.isHighlighted ? 0.6 : 1 } }
    }
}

// MARK: - Options card

/// Bottom card matching PlayerOptionsPanel: dim backdrop, 24-pt glass card, chip tabs,
/// checkmark rows. Content is data-driven so the player re-reads it after every tap.
final class PlayerOptionsCardView: UIView {

    struct Row {
        let title: String
        var detail: String? = nil
        var symbol: String? = nil
        var selected = false
        var isDestructive = false
        /// true → card closes after the action (e.g. "Load from Files").
        var closes = false
        let action: () -> Void
    }
    struct Tab {
        let title: String
        let rows: [Row]
        var footnote: String? = nil
    }

    /// Re-evaluated on every tap so checkmarks / counts stay current.
    var provider: (() -> [Tab])?
    var onClose: (() -> Void)?

    private var tabs: [Tab] = []
    private var tabIndex = 0

    private let dim   = UIView()
    private let card  = UIView()
    private let chips = UIStackView()
    private let list  = UIStackView()
    private var cardBottom: NSLayoutConstraint!

    init(initialTab: Int = 0) {
        tabIndex = initialTab
        super.init(frame: .zero)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Build

    private func build() {
        translatesAutoresizingMaskIntoConstraints = false

        dim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dim.alpha = 0
        dim.translatesAutoresizingMaskIntoConstraints = false
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeTapped)))
        addSubview(dim)

        card.layer.cornerRadius = 28
        card.layer.cornerCurve  = .continuous
        card.layer.borderWidth  = 1
        card.layer.borderColor  = DS.border.cgColor
        card.clipsToBounds      = true
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let blur = PlayerTheme.glass(.systemUltraThinMaterialDark)
        blur.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(blur)
        let tint = UIView()
        tint.backgroundColor = UIColor.black.withAlphaComponent(0.86)
        tint.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(tint)

        // Header (grabber + eyebrow + title + close) — drag to dismiss.
        let grabber = UIView()
        grabber.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        grabber.layer.cornerRadius = 2
        grabber.translatesAutoresizingMaskIntoConstraints = false

        let eyebrow = UILabel()
        eyebrow.text = "PLAYBACK"
        eyebrow.font = .systemFont(ofSize: 11, weight: .semibold)
        eyebrow.textColor = UIColor.white.withAlphaComponent(0.66)

        let title = UILabel()
        title.text = "Options"
        title.font = UIFont.systemFont(ofSize: 22, weight: .bold).rounded()
        title.textColor = .white

        let titles = UIStackView(arrangedSubviews: [eyebrow, title])
        titles.axis = .vertical; titles.spacing = 4

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
        close.tintColor = DS.textSecond
        close.backgroundColor = DS.bgCard
        close.layer.cornerRadius = 18
        close.layer.borderWidth = 1
        close.layer.borderColor = DS.border.cgColor
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = UIStackView(arrangedSubviews: [titles, UIView(), close])
        headerRow.alignment = .center

        let header = UIStackView(arrangedSubviews: [grabberHolder(grabber), headerRow])
        header.axis = .vertical; header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragHeader(_:))))

        // Chips
        let chipScroll = UIScrollView()
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chips.axis = .horizontal; chips.spacing = 8
        chips.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chips)

        // Rows
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.axis = .vertical; list.spacing = 12
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(list)

        [header, chipScroll, scroll].forEach { card.addSubview($0) }

        cardBottom = card.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -12)
        let maxH = card.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.92)
        let preferred = card.heightAnchor.constraint(equalToConstant: 520)
        preferred.priority = .defaultHigh
        let widthCap = card.widthAnchor.constraint(lessThanOrEqualToConstant: 680)
        let widthWant = card.widthAnchor.constraint(equalToConstant: 680)
        widthWant.priority = .defaultHigh   // fill up to 680 pt; the 12 pt side margins still win on small screens

        NSLayoutConstraint.activate([
            dim.topAnchor.constraint(equalTo: topAnchor),
            dim.bottomAnchor.constraint(equalTo: bottomAnchor),
            dim.leadingAnchor.constraint(equalTo: leadingAnchor),
            dim.trailingAnchor.constraint(equalTo: trailingAnchor),

            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),
            widthCap, widthWant, cardBottom, maxH, preferred,

            blur.topAnchor.constraint(equalTo: card.topAnchor),
            blur.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            tint.topAnchor.constraint(equalTo: card.topAnchor),
            tint.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 4),
            close.widthAnchor.constraint(equalToConstant: 36),
            close.heightAnchor.constraint(equalToConstant: 36),

            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            chipScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            chipScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            chipScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            chipScroll.heightAnchor.constraint(equalToConstant: 34),
            chips.topAnchor.constraint(equalTo: chipScroll.topAnchor),
            chips.bottomAnchor.constraint(equalTo: chipScroll.bottomAnchor),
            chips.leadingAnchor.constraint(equalTo: chipScroll.leadingAnchor),
            chips.trailingAnchor.constraint(equalTo: chipScroll.trailingAnchor),
            chips.heightAnchor.constraint(equalTo: chipScroll.heightAnchor),

            scroll.topAnchor.constraint(equalTo: chipScroll.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            list.topAnchor.constraint(equalTo: scroll.topAnchor),
            list.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
    }

    private func grabberHolder(_ g: UIView) -> UIView {
        let h = UIView()
        h.addSubview(g)
        NSLayoutConstraint.activate([
            g.centerXAnchor.constraint(equalTo: h.centerXAnchor),
            g.topAnchor.constraint(equalTo: h.topAnchor),
            g.bottomAnchor.constraint(equalTo: h.bottomAnchor),
        ])
        return h
    }

    // MARK: Show / hide

    func show(in parent: UIView) {
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: parent.topAnchor),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ])
        reload()
        parent.layoutIfNeeded()
        card.transform = CGAffineTransform(translationX: 0, y: bounds.height)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.86,
                       initialSpringVelocity: 0.2, options: .allowUserInteraction) {
            self.card.transform = .identity
            self.dim.alpha = 1
        }
    }

    func hide(completion: (() -> Void)? = nil) {
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.card.transform = CGAffineTransform(translationX: 0, y: self.bounds.height)
            self.dim.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
            completion?()
        }
    }

    @objc private func closeTapped() { onClose?() }

    @objc private func dragHeader(_ g: UIPanGestureRecognizer) {
        let dy = max(g.translation(in: self).y, 0)
        switch g.state {
        case .changed:
            card.transform = CGAffineTransform(translationX: 0, y: dy)
            dim.alpha = 1 - min(dy / 300, 1)
        case .ended, .cancelled:
            if dy > 90 || g.velocity(in: self).y > 800 { onClose?() }
            else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8,
                               initialSpringVelocity: 0, options: []) {
                    self.card.transform = .identity; self.dim.alpha = 1
                }
            }
        default: break
        }
    }

    // MARK: Content

    /// Re-reads the provider and redraws chips + rows (cheap; called after every tap).
    func reload() {
        tabs = provider?() ?? []
        tabIndex = min(tabIndex, max(tabs.count - 1, 0))

        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, t) in tabs.enumerated() { chips.addArrangedSubview(makeChip(t.title, on: i == tabIndex, tag: i)) }

        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard tabs.indices.contains(tabIndex) else { return }
        let tab = tabs[tabIndex]

        let cardStack = UIStackView()
        cardStack.axis = .vertical
        cardStack.backgroundColor = DS.bgCard
        cardStack.layer.cornerRadius = 16
        cardStack.layer.cornerCurve = .continuous
        cardStack.layer.borderWidth = 1
        cardStack.layer.borderColor = DS.border.cgColor
        cardStack.clipsToBounds = true
        for (i, r) in tab.rows.enumerated() {
            if i > 0 { cardStack.addArrangedSubview(divider()) }
            cardStack.addArrangedSubview(makeRow(r))
        }
        if tab.rows.isEmpty {
            let l = UILabel(); l.text = "Nothing here yet."
            l.font = .systemFont(ofSize: 13); l.textColor = DS.textMuted
            list.addArrangedSubview(l)
        } else {
            list.addArrangedSubview(cardStack)
        }
        if let note = tab.footnote {
            let l = UILabel(); l.text = note; l.numberOfLines = 0
            l.font = .systemFont(ofSize: 13); l.textColor = DS.textMuted
            list.addArrangedSubview(l)
        }
    }

    private func makeChip(_ title: String, on: Bool, tag: Int) -> UIButton {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        cfg.baseBackgroundColor = on ? .white : UIColor.white.withAlphaComponent(0.10)
        cfg.baseForegroundColor = on ? .black : .white
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var a = $0; a.font = .systemFont(ofSize: 13, weight: .semibold); return a
        }
        let b = UIButton(configuration: cfg)
        b.tag = tag
        b.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
        return b
    }

    @objc private func chipTapped(_ s: UIButton) {
        UISelectionFeedbackGenerator().selectionChanged()
        tabIndex = s.tag
        reload()
    }

    private func divider() -> UIView {
        let v = UIView()
        v.backgroundColor = DS.border
        v.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        return v
    }

    private func makeRow(_ r: Row) -> UIView {
        let control = RowControl()
        control.row = r

        let title = UILabel()
        title.text = r.title
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = r.isDestructive ? UIColor(hex: "#F87171") : .white
        let stack = UIStackView(arrangedSubviews: [title])
        stack.axis = .vertical; stack.spacing = 3
        if let d = r.detail, !d.isEmpty {
            let l = UILabel(); l.text = d; l.numberOfLines = 2
            l.font = .systemFont(ofSize: 12); l.textColor = DS.textMuted
            stack.addArrangedSubview(l)
        }

        var views: [UIView] = []
        if let s = r.symbol {
            let iv = UIImageView(image: UIImage(systemName: s,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)))
            iv.tintColor = PlayerTheme.accent
            iv.contentMode = .center
            iv.widthAnchor.constraint(equalToConstant: 30).isActive = true
            views.append(iv)
        }
        views.append(stack)
        views.append(UIView())
        if r.selected {
            let ck = UIImageView(image: UIImage(systemName: "checkmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)))
            ck.tintColor = PlayerTheme.accent
            views.append(ck)
        }
        let h = UIStackView(arrangedSubviews: views)
        h.spacing = 12; h.alignment = .center
        h.isUserInteractionEnabled = false
        h.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(h)
        NSLayoutConstraint.activate([
            h.topAnchor.constraint(equalTo: control.topAnchor, constant: 12),
            h.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -12),
            h.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 12),
            h.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -12),
        ])
        control.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
        return control
    }

    @objc private func rowTapped(_ s: RowControl) {
        guard let r = s.row else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        r.action()
        if r.closes { onClose?() } else { reload() }
    }

    private final class RowControl: UIControl {
        var row: Row?
        override var isHighlighted: Bool {
            didSet { backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.08) : .clear }
        }
    }
}

private extension UIFont {
    func rounded() -> UIFont {
        guard let d = fontDescriptor.withDesign(.rounded) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}

/// UIView backed by a CAGradientLayer (no manual frame bookkeeping).
final class PlayerGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradient: CAGradientLayer { layer as! CAGradientLayer }
    init(colors: [UIColor]) {
        super.init(frame: .zero)
        gradient.colors = colors.map(\.cgColor)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint   = CGPoint(x: 1, y: 1)
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Reconnect banner

/// Black-glass banner shown over the video while a network stream reconnects.
/// `failed == false`: spinner + message.  `failed == true`: warning icon + Retry / Close.
final class PlayerReconnectBanner: UIView {
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let icon = UIImageView(image: UIImage(systemName: "wifi.exclamationmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)))
    private let label = UILabel()
    private let retry = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private var trailing: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        PlayerTheme.backWithGlass(self, cornerRadius: 22)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        icon.tintColor = .white
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8

        PlayerTheme.styleChip(retry, symbol: "arrow.clockwise", title: "Retry")
        PlayerTheme.setChipActive(retry, true)
        PlayerTheme.styleChip(close, symbol: "xmark", title: nil)
        retry.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [spinner, icon, label, retry, close])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        trailing = row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            trailing,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        alpha = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(text: String, failed: Bool) {
        label.text = text
        if failed { spinner.stopAnimating() } else { spinner.startAnimating() }
        icon.isHidden  = !failed
        retry.isHidden = !failed
        close.isHidden = !failed
        trailing.constant = failed ? -4 : -16
    }

    func show(in parent: UIView, text: String, failed: Bool) {
        update(text: text, failed: failed)
        if superview !== parent {
            removeFromSuperview()
            parent.addSubview(self)
            NSLayoutConstraint.activate([
                centerXAnchor.constraint(equalTo: parent.centerXAnchor),
                topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor, constant: 76),
                widthAnchor.constraint(lessThanOrEqualTo: parent.widthAnchor, constant: -32),
            ])
        }
        parent.bringSubviewToFront(self)
        UIView.animate(withDuration: 0.2) { self.alpha = 1 }
    }

    func hide() {
        spinner.stopAnimating()
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in
            if self.alpha == 0 { self.removeFromSuperview() }
        }
    }

    @objc private func retryTapped() { onRetry?() }
    @objc private func closeTapped() { onClose?() }
}

// MARK: - Playback clock
//
// Smooth, accurate playback time for the player's timeline.
//
// VLC reports `time` in coarse steps (often 250 ms – 1 s) and keeps reporting the
// old time for a moment after a seek. This clock:
//  • runs on its own between VLC reports (anchor + elapsed × rate), so the seek
//    bar, labels and subtitles move every frame;
//  • snaps to VLC when the two drift apart by more than `snapThresholdMs`, and
//    otherwise eases toward VLC without stepping backwards;
//  • after a seek, shows the target at once and ignores VLC's stale reports until
//    VLC arrives near the target (or `seekHoldSeconds` pass);
//  • freezes on VLC's exact value while paused or buffering.

final class PlaybackClock {
    var snapThresholdMs: Int64 = 600
    var seekHoldSeconds: CFTimeInterval = 3

    private var anchorMs: Int64 = 0
    private var anchorAt: CFTimeInterval = 0
    private var running = false
    private var rate: Double = 1
    private var lastVLCMs: Int64 = -1
    private var seekTarget: Int64?
    private var seekDeadline: CFTimeInterval = 0

    /// True between a seek and VLC catching up with it.
    var isSeekPending: Bool { seekTarget != nil }

    func reset() {
        anchorMs = 0; anchorAt = 0; running = false; rate = 1
        lastVLCMs = -1; seekTarget = nil
    }

    func currentMs(at now: CFTimeInterval) -> Int64 {
        guard running else { return anchorMs }
        return max(0, anchorMs + Int64((now - anchorAt) * 1000 * rate))
    }

    /// Optimistic jump: the timeline shows `ms` right away.
    func seek(to ms: Int64, at now: CFTimeInterval) {
        anchorMs = max(0, ms); anchorAt = now
        seekTarget = anchorMs; seekDeadline = now + seekHoldSeconds
    }

    /// Feed VLC's latest reported time. Call on every VLC time change and every frame.
    func sync(vlcMs: Int64, playing: Bool, rate newRate: Float, at now: CFTimeInterval) {
        let r = newRate > 0 ? Double(newRate) : 1

        if let target = seekTarget {
            if abs(vlcMs - target) < 1_500 || now > seekDeadline {
                seekTarget = nil                      // VLC caught up: fall through and sync
            } else {
                // Still stale: keep showing the target, only follow play / pause.
                if playing != running { anchorMs = currentMs(at: now); anchorAt = now; running = playing }
                rate = r; lastVLCMs = vlcMs
                return
            }
        }

        guard playing else {
            // Paused / buffering: show exactly what VLC says.
            anchorMs = vlcMs; anchorAt = now
            running = false; rate = r; lastVLCMs = vlcMs
            return
        }
        if !running {
            anchorMs = vlcMs; anchorAt = now; running = true; rate = r; lastVLCMs = vlcMs
            return
        }
        if r != rate { anchorMs = currentMs(at: now); anchorAt = now; rate = r }
        guard vlcMs != lastVLCMs else { return }      // no new report: keep running
        lastVLCMs = vlcMs

        let predicted = currentMs(at: now)
        let drift = vlcMs - predicted
        if abs(drift) > snapThresholdMs {
            anchorMs = vlcMs                          // real jump (seek elsewhere, stall)
        } else {
            // Ease toward VLC; never step back more than 40 ms in one go.
            anchorMs = predicted + (drift > 0 ? drift / 4 : max(drift / 4, -40))
        }
        anchorAt = now
    }
}
