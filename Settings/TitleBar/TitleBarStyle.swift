//
//  TitleBarStyle.swift
//  The selectable chrome styles for the main screen (title bar + tab bar).
//

import SwiftUI

/// `.classic` is the original floating pill with no title bar. The other three
/// are flat, full-width layouts modelled on X, TikTok and YouTube.
enum TitleBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic, x, tiktok, youtube

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .x:       return "X"
        case .tiktok:  return "TikTok"
        case .youtube: return "YouTube"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "Floating pill tab bar, no title bar"
        case .x:       return "Avatar bar, underlined page tabs, flat icons"
        case .tiktok:  return "Centred page switch, raised centre button"
        case .youtube: return "Brand bar, page chips, labelled icons"
        }
    }

    var symbol: String {
        switch self {
        case .classic: return "capsule.fill"
        case .x:       return "person.crop.circle"
        case .tiktok:  return "play.square.stack"
        case .youtube: return "play.rectangle"
        }
    }

    var usesTitleBar: Bool { self != .classic }

    /// Tab labels are off in X (icons only) and on in TikTok / YouTube.
    var defaultShowsLabels: Bool { self == .tiktok || self == .youtube }

    var barBackground: Color { self == .youtube ? Color(hex: 0x0F0F0F) : .black }

    /// Line under the title bar.
    var topHairline: Color? { self == .x ? Color(hex: 0x2F3336) : nil }

    /// Line above the tab bar.
    var bottomHairline: Color? {
        switch self {
        case .classic: return nil
        case .x:       return Color(hex: 0x2F3336)
        case .tiktok:  return Color.white.opacity(0.12)
        case .youtube: return Color.white.opacity(0.08)
        }
    }
}
