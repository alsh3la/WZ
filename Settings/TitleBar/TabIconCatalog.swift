//
//  TabIconCatalog.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  TabIconCatalog.swift
//  Per-tab icon choices. A pick overrides the icon pack for that one tab.
//  Choices are stored by base symbol name; filled/outline are derived at runtime.
//

import UIKit

extension MainTab {
    /// Stable key for saving overrides (rawValue is order-dependent, so don't use it).
    var storageKey: String {
        switch self {
        case .inbox:   return "inbox"
        case .perks:   return "perks"
        case .folder:  return "folder"
        case .menu:    return "menu"
        case .browser: return "browser"
        case .tvShows: return "tvShows"
        case .music:   return "music"
        case .more:    return "more"
        }
    }
}

enum TabIconCatalog {
    /// Base symbol names offered for each tab. Missing symbols are filtered out at runtime.
    private static func candidates(for tab: MainTab) -> [String] {
        switch tab {
        case .inbox:
            return ["tray", "tray.full", "bell", "bell.badge", "envelope", "bubble.left",
                    "paperplane", "archivebox", "house", "newspaper"]
        case .tvShows:
            return ["play.rectangle", "play.tv", "tv", "film", "popcorn", "movieclapper",
                    "video", "play.circle", "theatermasks", "ticket"]
        case .folder:
            return ["folder", "books.vertical", "shippingbox", "archivebox", "externaldrive",
                    "doc", "square.stack", "tray.2", "internaldrive", "photo.on.rectangle"]
        case .menu:
            return ["line.horizontal.3", "square.grid.2x2", "sparkles", "slider.horizontal.3",
                    "wrench.and.screwdriver", "gearshape", "circle.grid.3x3", "person.crop.circle",
                    "ellipsis", "list.bullet"]
        case .browser:
            return ["safari", "globe", "globe.americas", "binoculars", "magnifyingglass",
                    "network", "link", "arrow.down.circle", "compass.drawing", "antenna.radiowaves.left.and.right"]
        case .perks:
            return ["shield.lefthalf.filled", "shield", "gamecontroller", "trophy", "crown",
                    "star", "bolt", "flame", "target", "medal"]
        case .music:
            return ["music.note", "music.note.list", "headphones", "waveform", "speaker.wave.2",
                    "guitars", "music.mic", "opticaldisc", "radio", "pianokeys"]
        case .more:
            return ["square.dashed", "ellipsis.circle", "circle.hexagongrid", "plus.square",
                    "timer", "hourglass", "scope", "brain.head.profile", "leaf", "moon"]
        }
    }

    /// Valid choices for a tab (symbols that don't exist on this iOS version are dropped).
    static func options(for tab: MainTab) -> [String] {
        candidates(for: tab).filter { UIImage(systemName: $0) != nil }
    }

    /// Filled + outline names for a base symbol. Falls back to the base when no `.fill` exists.
    static func pair(_ base: String) -> (filled: String, outline: String) {
        if base.hasSuffix(".fill") || base.hasSuffix(".filled") { return (base, base) }
        let fill = base + ".fill"
        return (UIImage(systemName: fill) != nil ? fill : base, base)
    }
}

extension TitleBarConfig {
    /// The symbol to draw for a tab: the user's override if set and valid, else the icon pack's.
    func symbol(for tab: MainTab, filled: Bool) -> String {
        if let base = tabIconOverrides[tab.storageKey] {
            let pair = TabIconCatalog.pair(base)
            let name = filled ? pair.filled : pair.outline
            if UIImage(systemName: name) != nil { return name }
        }
        return iconPack.symbol(for: tab, filled: filled)
    }
}