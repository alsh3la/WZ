//
//  TabIconPack.swift
//  Alternative SF Symbol sets for the eight tabs. Every name is checked at
//  runtime and falls back to the tab's original icon if a symbol is missing.
//

import UIKit

enum TabIconPack: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic, soft, playful, minimal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .soft:    return "Soft"
        case .playful: return "Playful"
        case .minimal: return "Minimal"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "Your original icons"
        case .soft:    return "Rounded, friendly shapes"
        case .playful: return "Trophy, popcorn, binoculars"
        case .minimal: return "Thin outlines only"
        }
    }

    /// Sample glyphs shown next to the pack in the customiser.
    var samples: [String] {
        [MainTab.inbox, .folder, .music].map { symbol(for: $0, filled: true) }
    }

    func symbol(for tab: MainTab, filled: Bool) -> String {
        let pair = symbols(for: tab)
        let name = filled ? pair.filled : pair.outline
        return UIImage(systemName: name) == nil ? tab.systemImage : name
    }

    private func symbols(for tab: MainTab) -> (filled: String, outline: String) {
        switch self {
        case .classic: return Self.classic(tab)
        case .soft:    return Self.soft(tab)
        case .playful: return Self.playful(tab)
        case .minimal: return Self.minimal(tab)
        }
    }

    private static func classic(_ tab: MainTab) -> (String, String) {
        switch tab {
        case .inbox:   return ("tray.fill", "tray")
        case .tvShows: return ("play.rectangle.fill", "play.rectangle")
        case .folder:  return ("folder.fill", "folder")
        case .menu:    return ("line.horizontal.3", "line.horizontal.3")
        case .browser: return ("safari.fill", "safari")
        case .perks:   return ("shield.lefthalf.filled", "shield.lefthalf.filled")
        case .music:   return ("music.note", "music.note")
        case .more:    return ("square.dashed", "square.dashed")
        }
    }

    private static func soft(_ tab: MainTab) -> (String, String) {
        switch tab {
        case .inbox:   return ("tray.full.fill", "tray.full")
        case .tvShows: return ("play.tv.fill", "play.tv")
        case .folder:  return ("books.vertical.fill", "books.vertical")
        case .menu:    return ("square.grid.2x2.fill", "square.grid.2x2")
        case .browser: return ("globe.americas.fill", "globe.americas")
        case .perks:   return ("gamecontroller.fill", "gamecontroller")
        case .music:   return ("music.note.list", "music.note.list")
        case .more:    return ("ellipsis.circle.fill", "ellipsis.circle")
        }
    }

    private static func playful(_ tab: MainTab) -> (String, String) {
        switch tab {
        case .inbox:   return ("bell.badge.fill", "bell.badge")
        case .tvShows: return ("popcorn.fill", "popcorn")
        case .folder:  return ("shippingbox.fill", "shippingbox")
        case .menu:    return ("sparkles", "sparkles")
        case .browser: return ("binoculars.fill", "binoculars")
        case .perks:   return ("trophy.fill", "trophy")
        case .music:   return ("headphones", "headphones")
        case .more:    return ("circle.hexagongrid.fill", "circle.hexagongrid")
        }
    }

    private static func minimal(_ tab: MainTab) -> (String, String) {
        switch tab {
        case .inbox:   return ("tray", "tray")
        case .tvShows: return ("play.rectangle", "play.rectangle")
        case .folder:  return ("folder", "folder")
        case .menu:    return ("line.horizontal.3", "line.horizontal.3")
        case .browser: return ("safari", "safari")
        case .perks:   return ("shield", "shield")
        case .music:   return ("music.note", "music.note")
        case .more:    return ("square.dashed", "square.dashed")
        }
    }
}
