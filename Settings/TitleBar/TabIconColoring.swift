//
//  TabIconColoring.swift
//  How the selected tab icon is coloured.
//

import Foundation

enum TabIconColoring: String, Codable, CaseIterable, Identifiable, Sendable {
    case mono, accent, gradient

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mono:     return "White"
        case .accent:   return "Accent"
        case .gradient: return "Gradient"
        }
    }
}
