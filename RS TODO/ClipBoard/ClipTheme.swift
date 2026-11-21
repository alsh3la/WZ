//
//  ClipTheme.swift
//  Grim
//
//  Created by rs on 20/11/2026.
//


//
//  ClipTheme.swift
//  Grim
//
//  Cloud Clipboard look: OLED dark, flat (no shadows, glows or gradients) and a
//  monochrome accent instead of the shared pink CODDS accent.
//  Change `accent` / `onAccent` here to re-tint the whole Clipboard feature.
//

import UIKit

enum ClipTheme {

    // MARK: Surfaces
    static let background   = UIColor.black
    static let card         = UIColor(white: 0.065, alpha: 1)
    static let cardPressed  = UIColor(white: 0.11,  alpha: 1)
    static let sheet        = UIColor(white: 0.055, alpha: 1)
    static let elevated     = UIColor(white: 0.10,  alpha: 1)
    static let input        = UIColor(white: 0.085, alpha: 1)
    static let border       = UIColor(white: 0.15,  alpha: 1)
    static let borderStrong = UIColor(white: 0.28,  alpha: 1)

    // MARK: Text
    static let textPrimary = UIColor(white: 0.94, alpha: 1)
    static let textSecond  = UIColor(white: 0.64, alpha: 1)
    static let textMuted   = UIColor(white: 0.42, alpha: 1)

    // MARK: Accent (monochrome)
    static let accent     = UIColor(white: 0.95, alpha: 1)
    static let onAccent   = UIColor.black
    static let accentFill = UIColor(white: 1, alpha: 0.08)

    // MARK: Status
    static let success   = UIColor(red:  48/255, green: 209/255, blue:  88/255, alpha: 1)
    static let warning   = UIColor(red: 255/255, green: 159/255, blue:  10/255, alpha: 1)
    static let danger    = UIColor(red: 255/255, green:  69/255, blue:  58/255, alpha: 1)
    static let link      = UIColor(red: 100/255, green: 170/255, blue: 255/255, alpha: 1)
    static let swipePin  = UIColor(white: 0.28, alpha: 1)
    static let swipeEdit = UIColor(red:  10/255, green: 132/255, blue: 255/255, alpha: 1)

    static let radius: CGFloat = 14

    // MARK: Buttons

    static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: size, weight: weight)
            return a
        }
    }

    /// Solid accent button (Save, Sign In, Copy All). Replaces whatever the shared
    /// sheet helper built, including its shadow / gradient.
    static func stylePrimary(_ button: UIButton, title: String? = nil) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title ?? currentTitle(of: button)
        cfg.baseBackgroundColor = accent
        cfg.baseForegroundColor = onAccent
        cfg.cornerStyle = .fixed
        cfg.background.cornerRadius = 12
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        cfg.titleTextAttributesTransformer = font(16, .semibold)
        apply(cfg, to: button)
    }

    /// Quiet outlined button (Cancel, Edit).
    static func styleSecondary(_ button: UIButton, title: String? = nil) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title ?? currentTitle(of: button)
        cfg.baseBackgroundColor = elevated
        cfg.baseForegroundColor = textPrimary
        cfg.background.strokeColor = border
        cfg.background.strokeWidth = 1
        cfg.cornerStyle = .fixed
        cfg.background.cornerRadius = 12
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        cfg.titleTextAttributesTransformer = font(16, .medium)
        apply(cfg, to: button)
    }

    /// Use instead of `setTitle(_:for:)` on buttons styled here.
    static func setTitle(_ title: String, on button: UIButton) {
        if button.configuration != nil { button.configuration?.title = title }
        else { button.setTitle(title, for: .normal) }
    }

    private static func currentTitle(of button: UIButton) -> String? {
        button.configuration?.title ?? button.title(for: .normal)
    }

    private static func apply(_ cfg: UIButton.Configuration, to button: UIButton) {
        // State-based values would override the configuration.
        for state: UIControl.State in [.normal, .highlighted, .disabled, .selected] {
            button.setTitle(nil, for: state)
            button.setTitleColor(nil, for: state)
            button.setBackgroundImage(nil, for: state)
        }
        button.backgroundColor = .clear
        button.layer.borderWidth = 0
        flatten(button)
        button.configuration = cfg
    }

    // MARK: Inputs

    static func styleInput(_ field: UITextField) {
        field.backgroundColor = input
        field.textColor = textPrimary
        field.tintColor = accent
        field.keyboardAppearance = .dark
        field.layer.borderColor = border.cgColor
        field.layer.borderWidth = 1
        flatten(field)
        if let text = field.placeholder {
            field.attributedPlaceholder = NSAttributedString(
                string: text, attributes: [.foregroundColor: textMuted])
        }
    }

    // MARK: Sheets / alerts / navigation

    /// Dark, flat card for sheets built on RSCodSheetViewController. Call after building.
    static func styleSheet(_ sheet: RSCodSheetViewController) {
        sheet.overrideUserInterfaceStyle = .dark
        sheet.card.backgroundColor = ClipTheme.sheet
        sheet.card.layer.borderWidth = 1
        sheet.card.layer.borderColor = border.cgColor
        neutralize(sheet.card)
    }

    static func styleAlert(_ alert: UIAlertController) {
        alert.overrideUserInterfaceStyle = .dark
        alert.view.tintColor = accent
    }

    static func navigationAppearance() -> UINavigationBarAppearance {
        let a = UINavigationBarAppearance()
        a.configureWithOpaqueBackground()
        a.backgroundColor = background
        a.shadowColor = border
        a.titleTextAttributes = [.foregroundColor: textPrimary]
        a.largeTitleTextAttributes = [.foregroundColor: textPrimary]
        return a
    }

    // MARK: Glow / pink removal

    /// No shadow, no gradient layers.
    static func flatten(_ view: UIView) {
        view.layer.shadowOpacity = 0
        view.layer.shadowRadius = 0
        view.layer.sublayers?.forEach { if $0 is CAGradientLayer { $0.isHidden = true } }
    }

    /// Walks views built by the shared helpers (headers, labels, grabber…): removes
    /// shadows / gradients and swaps any pink tint, text, fill or border for neutrals.
    static func neutralize(_ view: UIView) {
        flatten(view)
        if isPink(view.tintColor) { view.tintColor = accent }
        if let bg = view.backgroundColor, isPink(bg) {
            view.backgroundColor = alpha(of: bg) > 0.5 ? borderStrong : accentFill
        }
        if let cg = view.layer.borderColor, isPink(UIColor(cgColor: cg)) {
            view.layer.borderColor = border.cgColor
        }
        if let label = view as? UILabel, let color = label.textColor, isPink(color) {
            label.textColor = textPrimary
        }
        if let toggle = view as? UISwitch, let color = toggle.onTintColor, isPink(color) {
            toggle.onTintColor = success
        }
        view.subviews.forEach(neutralize)
    }

    /// Pink / magenta / rose (hue ≈ 280°–355°). Reds (danger) are left alone.
    static func isPink(_ color: UIColor?) -> Bool {
        guard let color else { return false }
        let c = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard c.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return false }
        return s > 0.25 && b > 0.25 && h >= 0.78 && h <= 0.985
    }

    private static func alpha(of color: UIColor) -> CGFloat {
        var a: CGFloat = 0
        color.getWhite(nil, alpha: &a)
        return a
    }
}