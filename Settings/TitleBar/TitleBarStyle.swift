//
//  TitleBarStyle.swift
//  The selectable chrome styles for the main screen (title bar + tab bar).
//

import SwiftUI

/// `.classic` is the original floating pill with no title bar. The others are
/// flat, full-width layouts modelled on X, TikTok and YouTube. `.xBlack` is an
/// upgraded pure-black take on X: glass buttons and a sliding pill page switch.
enum TitleBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic, x, xBlack, tiktok, youtube

    var id: String { rawValue }

    /// Unknown / retired values (e.g. the old "xDim") fall back instead of
    /// failing the whole saved config.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "xDim": self = .xBlack
        default:     self = TitleBarStyle(rawValue: raw) ?? .classic
        }
    }

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .x:       return "X"
        case .xBlack:  return "X Black"
        case .tiktok:  return "TikTok"
        case .youtube: return "YouTube"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "Floating pill tab bar, no title bar"
        case .x:       return "Avatar bar, underlined page tabs, flat icons"
        case .xBlack:  return "Pure black, glass buttons, sliding page switch"
        case .tiktok:  return "Centred page switch, raised centre button"
        case .youtube: return "Brand bar, page chips, labelled icons"
        }
    }

    var symbol: String {
        switch self {
        case .classic: return "capsule.fill"
        case .x:       return "person.crop.circle"
        case .xBlack:  return "circle.lefthalf.filled"
        case .tiktok:  return "play.square.stack"
        case .youtube: return "play.rectangle"
        }
    }

    var usesTitleBar: Bool { self != .classic }

    /// Tab labels are off in X (icons only) and on in TikTok / YouTube.
    var defaultShowsLabels: Bool { self == .tiktok || self == .youtube }

    var barBackground: Color { self == .youtube ? Color(hex: 0x0F0F0F) : .black }

    /// Line under the title bar.
    var topHairline: Color? {
        switch self {
        case .x:      return Color(hex: 0x2F3336)
        case .xBlack: return Color.white.opacity(0.08)
        default:      return nil
        }
    }

    /// Line above the tab bar.
    var bottomHairline: Color? {
        switch self {
        case .classic: return nil
        case .x:       return Color(hex: 0x2F3336)
        case .xBlack:  return Color.white.opacity(0.08)
        case .tiktok:  return Color.white.opacity(0.12)
        case .youtube: return Color.white.opacity(0.08)
        }
    }

    /// Unselected tab icon colour.
    var idleIconColor: Color {
        switch self {
        case .x, .xBlack: return Color(hex: 0x71767B)
        case .tiktok:     return Color.white.opacity(0.6)
        default:          return Color.white.opacity(0.85)
        }
    }

    /// Unselected page-tab text colour in the title bar.
    var idleTextColor: Color {
        switch self {
        case .xBlack: return Color(hex: 0x71767B)
        default:      return Color.white.opacity(0.5)
        }
    }
}
