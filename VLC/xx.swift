
//  UIColor+Hex.swift
//
//  Adds UIColor(hex:) so hex-string color literals used throughout the UI
//  (e.g. UIColor(hex: "#2A2A3A")) resolve correctly.
//

import UIKit

extension UIColor {
    /// Creates a color from a hex string. Accepts "#RRGGBB", "RRGGBB",
    /// "#RRGGBBAA", or "RRGGBBAA".
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }

        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)

        let r, g, b, a: CGFloat
        switch s.count {
        case 8: // RRGGBBAA
            r = CGFloat((value & 0xFF000000) >> 24) / 255
            g = CGFloat((value & 0x00FF0000) >> 16) / 255
            b = CGFloat((value & 0x0000FF00) >> 8)  / 255
            a = CGFloat(value & 0x000000FF) / 255
        case 6: // RRGGBB
            r = CGFloat((value & 0xFF0000) >> 16) / 255
            g = CGFloat((value & 0x00FF00) >> 8)  / 255
            b = CGFloat(value & 0x0000FF) / 255
            a = 1.0
        default:
            r = 0; g = 0; b = 0; a = 1.0
        }

        self.init(red: r, green: g, blue: b, alpha: a)
    }
}
