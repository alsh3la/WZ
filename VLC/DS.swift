//
//  DS.swift
//  Grim
//
//  Created by rs on 29/08/2026.
//


//
//  DS.swift
//
//  Minimal dark/OLED design-system token set.
//  Add more tokens here as other screens need them.
//

import UIKit

enum DS {
    // MARK: Backgrounds
    static let bgPrimary = UIColor(red: 0x0A/255, green: 0x0A/255, blue: 0x0F/255, alpha: 1)
    static let bgCard    = UIColor(red: 0x11/255, green: 0x11/255, blue: 0x18/255, alpha: 1)

    // MARK: Accent
    static let accent    = UIColor(red: 0x7B/255, green: 0x6F/255, blue: 0xFF/255, alpha: 1)
    static let accentDim = accent.withAlphaComponent(0.4)

    // MARK: Text
    static let textPrimary = UIColor.white
    static let textSecond  = UIColor.white.withAlphaComponent(0.6)
    static let textMuted   = UIColor.white.withAlphaComponent(0.35)

    // MARK: Lines
    static let border = UIColor.white.withAlphaComponent(0.08)
}
